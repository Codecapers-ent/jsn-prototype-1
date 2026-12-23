//
// Provides the pure cryptography primitives the node:crypto module is built on:
// hash functions, HMAC, the PBKDF2, HKDF and scrypt key derivation functions,
// AES in the modes Node.js exposes, ChaCha20 and ChaCha20-Poly1305, a
// constant-time comparison, an unbiased bounded random integer and UUID
// formatting. The file imports only the Zig standard library and no part of
// the jsn runtime, so it compiles into the freestanding runtime image: it uses
// no threads, no file system and no input or output, and it allocates only
// through an allocator a caller passes in, for scrypt and for the AES-CCM
// message buffering described on the Cipher type. Hash, AES-128, AES-256,
// GHASH, Poly1305 and ChaCha20 work comes from std.crypto. RIPEMD-160 and
// AES-192 are implemented here because std.crypto has neither, and AES-GCM,
// AES-CCM and ChaCha20-Poly1305 are assembled here from those pieces because
// the std.crypto forms are one-shot, take only 128-bit and 256-bit AES keys
// and fix the nonce and tag lengths Node.js lets a program choose.
// docs/node-modules.md explains how built-in modules work.
//
const std = @import("std");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const Md5 = std.crypto.hash.Md5;
const Sha1 = std.crypto.hash.Sha1;
const Sha224 = std.crypto.hash.sha2.Sha224;
const Sha256 = std.crypto.hash.sha2.Sha256;
const Sha384 = std.crypto.hash.sha2.Sha384;
const Sha512 = std.crypto.hash.sha2.Sha512;
const Sha512_224 = std.crypto.hash.sha2.Sha512_224;
const Sha512_256 = std.crypto.hash.sha2.Sha512_256;
const Sha3_224 = std.crypto.hash.sha3.Sha3_224;
const Sha3_256 = std.crypto.hash.sha3.Sha3_256;
const Sha3_384 = std.crypto.hash.sha3.Sha3_384;
const Sha3_512 = std.crypto.hash.sha3.Sha3_512;
const Shake128 = std.crypto.hash.sha3.Shake128;
const Shake256 = std.crypto.hash.sha3.Shake256;
const Blake2b512 = std.crypto.hash.blake2.Blake2b512;
const Blake2s256 = std.crypto.hash.blake2.Blake2s256;
const Ghash = std.crypto.onetimeauth.Ghash;
const Poly1305 = std.crypto.onetimeauth.Poly1305;
const ChaCha20IETF = std.crypto.stream.chacha.ChaCha20IETF;

//
// Names every hash algorithm node:crypto offers through createHash and
// createHmac that this file implements, in the order the node:crypto layer
// lists them. The SHAKE entries are extendable-output functions: a caller
// chooses the output length, and hash_digest_length gives the length Node.js
// uses when a program chooses none. Algorithms OpenSSL offers that Node.js
// programs can reach but this file leaves out, such as SM3, Keccak and the
// combined MD5-SHA1, have no entry here, so a name lookup for one of them
// returns null and the node:crypto layer reports it as unsupported.
//
pub const HashAlgorithm = enum {
    md5,
    sha1,
    sha224,
    sha256,
    sha384,
    sha512,
    sha512_224,
    sha512_256,
    sha3_224,
    sha3_256,
    sha3_384,
    sha3_512,
    shake128,
    shake256,
    blake2b512,
    blake2s256,
    ripemd160,
};

//
// Converts a hash algorithm name as a JavaScript program writes it into the
// algorithm it names, or null when the name names no algorithm this file
// implements. Matching ignores letter case and accepts the alias forms
// OpenSSL registers and Node.js therefore accepts: hyphenated forms such as
// "sha-256" and "sha3-256", the "sha2-256" family, the signature forms
// "RSA-SHA256", "sha256WithRSAEncryption" and
// "id-rsassa-pkcs1-v1_5-with-sha3-256", and "ripemd", "rmd160",
// "blake2b-512", "blake2s-256", "shake-128" and "shake-256". The truncated
// forms "sha256-192" and "sha2-256/192" return null because no algorithm
// here produces a 192-bit SHA-256 digest.
//
pub fn hash_algorithm_from_name(name: []const u8) ?HashAlgorithm {
    assert(name.len < 1024);
    assert(@intFromEnum(HashAlgorithm.ripemd160) == 16);
    if (name.len == 0 or name.len > 64) {
        return null;
    }
    var lowered: [64]u8 = undefined;
    for (name, 0..) |character, index| {
        lowered[index] = std.ascii.toLower(character);
    }
    const text = lowered[0..name.len];
    const direct = hash_algorithm_from_lowered_name(text);
    if (direct != null) {
        return direct;
    }
    var trimmed = text;
    const prefixes = [_][]const u8{
        "id-rsassa-pkcs1-v1_5-with-",
        "rsa-",
        "ssl3-",
    };
    for (prefixes) |prefix| {
        if (std.mem.startsWith(u8, trimmed, prefix)) {
            trimmed = trimmed[prefix.len..];
            break;
        }
    }
    const suffixes = [_][]const u8{
        "withrsaencryption",
        "withrsa",
    };
    for (suffixes) |suffix| {
        if (std.mem.endsWith(u8, trimmed, suffix)) {
            trimmed = trimmed[0 .. trimmed.len - suffix.len];
            break;
        }
    }
    if (trimmed.len == text.len) {
        return null;
    }
    return hash_algorithm_from_lowered_name(trimmed);
}

//
// Converts a lower-case hash algorithm name with no signature prefix or
// suffix into the algorithm it names, or null when it names none of them.
// hash_algorithm_from_name lower-cases and trims a program's name and then
// calls this, so every alias lives in one table here.
//
pub fn hash_algorithm_from_lowered_name(name: []const u8) ?HashAlgorithm {
    assert(name.len <= 64);
    assert(@intFromEnum(HashAlgorithm.md5) == 0);
    const aliases = [_]struct {
        //
        // The lower-case alias a program may write for the algorithm.
        //
        name: []const u8,
        //
        // The algorithm the alias names.
        //
        algorithm: HashAlgorithm,
    }{
        .{ .name = "md5", .algorithm = .md5 },
        .{ .name = "sha1", .algorithm = .sha1 },
        .{ .name = "sha-1", .algorithm = .sha1 },
        .{ .name = "sha224", .algorithm = .sha224 },
        .{ .name = "sha-224", .algorithm = .sha224 },
        .{ .name = "sha2-224", .algorithm = .sha224 },
        .{ .name = "sha256", .algorithm = .sha256 },
        .{ .name = "sha-256", .algorithm = .sha256 },
        .{ .name = "sha2-256", .algorithm = .sha256 },
        .{ .name = "sha384", .algorithm = .sha384 },
        .{ .name = "sha-384", .algorithm = .sha384 },
        .{ .name = "sha2-384", .algorithm = .sha384 },
        .{ .name = "sha512", .algorithm = .sha512 },
        .{ .name = "sha-512", .algorithm = .sha512 },
        .{ .name = "sha2-512", .algorithm = .sha512 },
        .{ .name = "sha512-224", .algorithm = .sha512_224 },
        .{ .name = "sha-512/224", .algorithm = .sha512_224 },
        .{ .name = "sha2-512/224", .algorithm = .sha512_224 },
        .{ .name = "rsa-sha512/224", .algorithm = .sha512_224 },
        .{ .name = "sha512-256", .algorithm = .sha512_256 },
        .{ .name = "sha-512/256", .algorithm = .sha512_256 },
        .{ .name = "sha2-512/256", .algorithm = .sha512_256 },
        .{ .name = "rsa-sha512/256", .algorithm = .sha512_256 },
        .{ .name = "sha3-224", .algorithm = .sha3_224 },
        .{ .name = "sha3-256", .algorithm = .sha3_256 },
        .{ .name = "sha3-384", .algorithm = .sha3_384 },
        .{ .name = "sha3-512", .algorithm = .sha3_512 },
        .{ .name = "shake128", .algorithm = .shake128 },
        .{ .name = "shake-128", .algorithm = .shake128 },
        .{ .name = "shake256", .algorithm = .shake256 },
        .{ .name = "shake-256", .algorithm = .shake256 },
        .{ .name = "blake2b512", .algorithm = .blake2b512 },
        .{ .name = "blake2b-512", .algorithm = .blake2b512 },
        .{ .name = "blake2s256", .algorithm = .blake2s256 },
        .{ .name = "blake2s-256", .algorithm = .blake2s256 },
        .{ .name = "ripemd160", .algorithm = .ripemd160 },
        .{ .name = "ripemd-160", .algorithm = .ripemd160 },
        .{ .name = "ripemd", .algorithm = .ripemd160 },
        .{ .name = "rmd160", .algorithm = .ripemd160 },
    };
    for (aliases) |alias| {
        if (std.mem.eql(u8, name, alias.name)) {
            return alias.algorithm;
        }
    }
    return null;
}

//
// Returns the digest length in bytes of a hash algorithm, for sizing the
// buffer a caller hands to Hasher.final and for the digest size node:crypto
// reports. For the SHAKE algorithms the result is the output length Node.js
// uses when a program sets no outputLength option, 16 bytes for SHAKE128 and
// 32 bytes for SHAKE256, even though a caller may ask Hasher.final for any
// other length from a SHAKE state.
//
pub fn hash_digest_length(algorithm: HashAlgorithm) u32 {
    assert(@intFromEnum(algorithm) <= 16);
    assert(Md5.digest_length == 16);
    const length: u32 = switch (algorithm) {
        .md5 => Md5.digest_length,
        .sha1 => Sha1.digest_length,
        .sha224 => Sha224.digest_length,
        .sha256 => Sha256.digest_length,
        .sha384 => Sha384.digest_length,
        .sha512 => Sha512.digest_length,
        .sha512_224 => Sha512_224.digest_length,
        .sha512_256 => Sha512_256.digest_length,
        .sha3_224 => Sha3_224.digest_length,
        .sha3_256 => Sha3_256.digest_length,
        .sha3_384 => Sha3_384.digest_length,
        .sha3_512 => Sha3_512.digest_length,
        .shake128 => 16,
        .shake256 => 32,
        .blake2b512 => Blake2b512.digest_length,
        .blake2s256 => Blake2s256.digest_length,
        .ripemd160 => Ripemd160.digest_length,
    };
    assert(length >= 16);
    assert(length <= 64);
    return length;
}

//
// Returns the block length in bytes of a hash algorithm, the length HMAC
// pads and truncates its key to and the block size node:crypto reports. For
// the SHA-3 and SHAKE algorithms the result is the sponge rate, the value
// OpenSSL reports as their block size.
//
pub fn hash_block_length(algorithm: HashAlgorithm) u32 {
    assert(@intFromEnum(algorithm) <= 16);
    assert(Sha256.block_length == 64);
    const length: u32 = switch (algorithm) {
        .md5 => Md5.block_length,
        .sha1 => Sha1.block_length,
        .sha224 => Sha224.block_length,
        .sha256 => Sha256.block_length,
        .sha384 => Sha384.block_length,
        .sha512 => Sha512.block_length,
        .sha512_224 => Sha512_224.block_length,
        .sha512_256 => Sha512_256.block_length,
        .sha3_224 => Sha3_224.block_length,
        .sha3_256 => Sha3_256.block_length,
        .sha3_384 => Sha3_384.block_length,
        .sha3_512 => Sha3_512.block_length,
        .shake128 => Shake128.block_length,
        .shake256 => Shake256.block_length,
        .blake2b512 => Blake2b512.block_length,
        .blake2s256 => Blake2s256.block_length,
        .ripemd160 => Ripemd160.block_length,
    };
    assert(length >= 64);
    assert(length <= 168);
    return length;
}

//
// Holds the streaming state of a RIPEMD-160 hash, which std.crypto does not
// provide. The layout follows the std.crypto hash types, with init, update
// and final functions of the same names, so Hasher treats it like the others.
//
pub const Ripemd160 = struct {
    //
    // The five 32-bit chaining words the compression function updates, in the
    // order the final digest writes them out little-endian.
    //
    state_words: [5]u32,
    //
    // The bytes of the current incomplete 64-byte block, waiting for the rest
    // of the block or for the final padding.
    //
    buffer: [64]u8,
    //
    // The count of valid bytes in buffer, always below the block length.
    //
    buffer_length: u32,
    //
    // The count of message bytes update has taken, for the length the final
    // padding encodes.
    //
    total_length: u64,

    //
    // The block length in bytes the compression function works on.
    //
    pub const block_length = 64;
    //
    // The digest length in bytes final writes.
    //
    pub const digest_length = 20;

    //
    // Creates a RIPEMD-160 state holding the initial chaining words the
    // specification fixes, ready for update to feed message bytes into.
    //
    pub fn init() Ripemd160 {
        assert(block_length == 64);
        assert(digest_length == 20);
        return Ripemd160{
            .state_words = [_]u32{
                0x67452301,
                0xefcdab89,
                0x98badcfe,
                0x10325476,
                0xc3d2e1f0,
            },
            .buffer = [_]u8{0} ** 64,
            .buffer_length = 0,
            .total_length = 0,
        };
    }

    //
    // Feeds message bytes into the state, compressing each full 64-byte
    // block as it fills and keeping a trailing partial block in the buffer
    // for the next call or for final.
    //
    pub fn update(self: *Ripemd160, data: []const u8) void {
        assert(self.buffer_length < block_length);
        assert(self.total_length + data.len >= self.total_length);
        self.total_length += data.len;
        var remaining = data;
        if (self.buffer_length > 0) {
            const wanted = @min(block_length - self.buffer_length, remaining.len);
            @memcpy(
                self.buffer[self.buffer_length..][0..wanted],
                remaining[0..wanted],
            );
            self.buffer_length += @intCast(wanted);
            remaining = remaining[wanted..];
            if (self.buffer_length == block_length) {
                ripemd160_compress(self, &self.buffer);
                self.buffer_length = 0;
            }
        }
        while (remaining.len >= block_length) {
            ripemd160_compress(self, remaining[0..block_length]);
            remaining = remaining[block_length..];
        }
        if (remaining.len > 0) {
            @memcpy(self.buffer[0..remaining.len], remaining);
            self.buffer_length = @intCast(remaining.len);
        }
        assert(self.buffer_length < block_length);
    }

    //
    // Writes the 20-byte digest of every byte update has taken into out,
    // after padding the buffered tail with a one bit, zeros and the message
    // bit length little-endian, as the specification requires. The state is
    // spent afterwards, as with the std.crypto hash types.
    //
    pub fn final(self: *Ripemd160, out: *[digest_length]u8) void {
        assert(self.buffer_length < block_length);
        assert(out.len == digest_length);
        const bit_length = self.total_length * 8;
        var padding = [_]u8{0} ** 72;
        padding[0] = 0x80;
        var padding_length: usize = block_length - self.buffer_length;
        if (padding_length < 9) {
            padding_length += block_length;
        }
        std.mem.writeInt(
            u64,
            padding[padding_length - 8 ..][0..8],
            bit_length,
            .little,
        );
        const saved_total = self.total_length;
        self.update(padding[0..padding_length]);
        assert(self.buffer_length == 0);
        assert(self.total_length == saved_total + padding_length);
        for (self.state_words, 0..) |word, index| {
            std.mem.writeInt(u32, out[index * 4 ..][0..4], word, .little);
        }
    }
};

//
// Compresses one 64-byte block into a RIPEMD-160 state, running the two
// parallel lines of 80 steps the specification defines and combining them
// into the chaining words. Ripemd160.update calls it for each full block and
// Ripemd160.final reaches it through update for the padded tail.
//
pub fn ripemd160_compress(state: *Ripemd160, block: *const [64]u8) void {
    assert(block.len == Ripemd160.block_length);
    assert(state.buffer_length <= Ripemd160.block_length);
    var words: [16]u32 = undefined;
    for (&words, 0..) |*word, index| {
        word.* = std.mem.readInt(u32, block[index * 4 ..][0..4], .little);
    }
    const left_order = [80]u8{
        0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15,
        7, 4, 13, 1, 10, 6, 15, 3, 12, 0, 9, 5, 2, 14, 11, 8,
        3, 10, 14, 4, 9, 15, 8, 1, 2, 7, 0, 6, 13, 11, 5, 12,
        1, 9, 11, 10, 0, 8, 12, 4, 13, 3, 7, 15, 14, 5, 6, 2,
        4, 0, 5, 9, 7, 12, 2, 10, 14, 1, 3, 8, 11, 6, 15, 13,
    };
    const right_order = [80]u8{
        5, 14, 7, 0, 9, 2, 11, 4, 13, 6, 15, 8, 1, 10, 3, 12,
        6, 11, 3, 7, 0, 13, 5, 10, 14, 15, 8, 12, 4, 9, 1, 2,
        15, 5, 1, 3, 7, 14, 6, 9, 11, 8, 12, 2, 10, 0, 4, 13,
        8, 6, 4, 1, 3, 11, 15, 0, 5, 12, 2, 13, 9, 7, 10, 14,
        12, 15, 10, 4, 1, 5, 8, 7, 6, 2, 13, 14, 0, 3, 9, 11,
    };
    const left_rotations = [80]u5{
        11, 14, 15, 12, 5, 8, 7, 9, 11, 13, 14, 15, 6, 7, 9, 8,
        7, 6, 8, 13, 11, 9, 7, 15, 7, 12, 15, 9, 11, 7, 13, 12,
        11, 13, 6, 7, 14, 9, 13, 15, 14, 8, 13, 6, 5, 12, 7, 5,
        11, 12, 14, 15, 14, 15, 9, 8, 9, 14, 5, 6, 8, 6, 5, 12,
        9, 15, 5, 11, 6, 8, 13, 12, 5, 12, 13, 14, 11, 8, 5, 6,
    };
    const right_rotations = [80]u5{
        8, 9, 9, 11, 13, 15, 15, 5, 7, 7, 8, 11, 14, 14, 12, 6,
        9, 13, 15, 7, 12, 8, 9, 11, 7, 7, 12, 7, 6, 15, 13, 11,
        9, 7, 15, 11, 8, 6, 6, 14, 12, 13, 5, 14, 13, 13, 7, 5,
        15, 5, 8, 11, 14, 14, 6, 14, 6, 9, 12, 9, 12, 5, 15, 8,
        8, 5, 12, 9, 12, 5, 14, 6, 8, 13, 6, 5, 15, 13, 11, 11,
    };
    const left_constants = [5]u32{
        0x00000000,
        0x5a827999,
        0x6ed9eba1,
        0x8f1bbcdc,
        0xa953fd4e,
    };
    const right_constants = [5]u32{
        0x50a28be6,
        0x5c4dd124,
        0x6d703ef3,
        0x7a6d76e9,
        0x00000000,
    };
    var left = state.state_words;
    var right = state.state_words;
    for (0..80) |step| {
        const group = step / 16;
        left = ripemd160_step(
            left,
            ripemd160_function(@intCast(group), left[1], left[2], left[3]),
            words[left_order[step]],
            left_constants[group],
            left_rotations[step],
        );
        right = ripemd160_step(
            right,
            ripemd160_function(@intCast(4 - group), right[1], right[2], right[3]),
            words[right_order[step]],
            right_constants[group],
            right_rotations[step],
        );
    }
    const combined = state.state_words[1] +% left[2] +% right[3];
    state.state_words[1] = state.state_words[2] +% left[3] +% right[4];
    state.state_words[2] = state.state_words[3] +% left[4] +% right[0];
    state.state_words[3] = state.state_words[4] +% left[0] +% right[1];
    state.state_words[4] = state.state_words[0] +% left[1] +% right[2];
    state.state_words[0] = combined;
    assert(state.state_words.len == 5);
}

//
// Runs one RIPEMD-160 step on the five working words of a line: adds the
// function result, the message word and the round constant into the first
// word, rotates the sum, adds the fifth word, then rotates the word
// positions with the third word turned by ten bits, as the specification
// defines the step. ripemd160_compress calls it 160 times per block.
//
pub fn ripemd160_step(
    words: [5]u32,
    function_result: u32,
    message_word: u32,
    constant: u32,
    rotation: u5,
) [5]u32 {
    assert(rotation >= 5);
    assert(rotation <= 15);
    const sum = words[0] +% function_result +% message_word +% constant;
    const turned = std.math.rotl(u32, sum, rotation) +% words[4];
    return [5]u32{
        words[4],
        turned,
        words[1],
        std.math.rotl(u32, words[2], 10),
        words[3],
    };
}

//
// Computes one of the five RIPEMD-160 boolean functions, selected by group
// from 0 to 4, on three working words. The left line of ripemd160_compress
// runs the functions in group order and the right line runs them in reverse
// order, which is what makes the two lines differ.
//
pub fn ripemd160_function(group: u32, first: u32, second: u32, third: u32) u32 {
    assert(group <= 4);
    assert(second | third | ~(second | third) == 0xffffffff);
    const result: u32 = switch (group) {
        0 => first ^ second ^ third,
        1 => (first & second) | (~first & third),
        2 => (first | ~second) ^ third,
        3 => (first & third) | (second & ~third),
        else => first ^ (second | ~third),
    };
    assert(group <= 4);
    return result;
}

//
// Holds a streaming hash state for any algorithm in HashAlgorithm, so the
// node:crypto layer holds one type behind createHash and createHmac whatever
// algorithm a program names. The state is a tagged union over the std.crypto
// hash states and the RIPEMD-160 state above, tagged by the algorithm itself
// so the tag and the algorithm field cannot disagree.
//
pub const Hasher = struct {
    //
    // The algorithm this state hashes with, fixed at init.
    //
    algorithm: HashAlgorithm,
    //
    // The streaming state of the algorithm, in the union arm the algorithm
    // selects.
    //
    state: State,

    //
    // The union of the per-algorithm streaming states, tagged by
    // HashAlgorithm so each arm name is the algorithm it serves.
    //
    pub const State = union(HashAlgorithm) {
        md5: Md5,
        sha1: Sha1,
        sha224: Sha224,
        sha256: Sha256,
        sha384: Sha384,
        sha512: Sha512,
        sha512_224: Sha512_224,
        sha512_256: Sha512_256,
        sha3_224: Sha3_224,
        sha3_256: Sha3_256,
        sha3_384: Sha3_384,
        sha3_512: Sha3_512,
        shake128: Shake128,
        shake256: Shake256,
        blake2b512: Blake2b512,
        blake2s256: Blake2s256,
        ripemd160: Ripemd160,
    };

    //
    // Creates a hash state for an algorithm, ready for update to feed message
    // bytes into. The result is a value the caller owns and may copy with
    // copy to fork the stream, as node:crypto's Hash.copy requires.
    //
    pub fn init(algorithm: HashAlgorithm) Hasher {
        assert(hash_digest_length(algorithm) >= 16);
        assert(hash_block_length(algorithm) >= 64);
        const state: State = switch (algorithm) {
            .md5 => State{ .md5 = Md5.init(.{}) },
            .sha1 => State{ .sha1 = Sha1.init(.{}) },
            .sha224 => State{ .sha224 = Sha224.init(.{}) },
            .sha256 => State{ .sha256 = Sha256.init(.{}) },
            .sha384 => State{ .sha384 = Sha384.init(.{}) },
            .sha512 => State{ .sha512 = Sha512.init(.{}) },
            .sha512_224 => State{ .sha512_224 = Sha512_224.init(.{}) },
            .sha512_256 => State{ .sha512_256 = Sha512_256.init(.{}) },
            .sha3_224 => State{ .sha3_224 = Sha3_224.init(.{}) },
            .sha3_256 => State{ .sha3_256 = Sha3_256.init(.{}) },
            .sha3_384 => State{ .sha3_384 = Sha3_384.init(.{}) },
            .sha3_512 => State{ .sha3_512 = Sha3_512.init(.{}) },
            .shake128 => State{ .shake128 = Shake128.init(.{}) },
            .shake256 => State{ .shake256 = Shake256.init(.{}) },
            .blake2b512 => State{ .blake2b512 = Blake2b512.init(.{}) },
            .blake2s256 => State{ .blake2s256 = Blake2s256.init(.{}) },
            .ripemd160 => State{ .ripemd160 = Ripemd160.init() },
        };
        assert(@intFromEnum(algorithm) == @intFromEnum(state));
        return Hasher{
            .algorithm = algorithm,
            .state = state,
        };
    }

    //
    // Feeds message bytes into the state. Calls may split the message at any
    // boundary, and an empty slice changes the state in no way, matching how
    // node:crypto's Hash.update takes chunks from a stream.
    //
    pub fn update(self: *Hasher, data: []const u8) void {
        assert(@intFromEnum(self.algorithm) == @intFromEnum(self.state));
        assert(hash_digest_length(self.algorithm) >= 16);
        switch (self.state) {
            inline else => |*algorithm_state| algorithm_state.update(data),
        }
    }

    //
    // Writes the digest of every byte update has taken into out and spends
    // the state. The length of out is the digest length hash_digest_length
    // gives, except for the SHAKE algorithms, where out may hold any positive
    // length and the state squeezes that many bytes, which is how a program's
    // outputLength option reaches the hash.
    //
    pub fn final(self: *Hasher, out: []u8) void {
        assert(out.len > 0 or self.algorithm == .shake128 or self.algorithm == .shake256);
        assert(@intFromEnum(self.algorithm) == @intFromEnum(self.state));
        switch (self.state) {
            .shake128 => |*algorithm_state| algorithm_state.final(out),
            .shake256 => |*algorithm_state| algorithm_state.final(out),
            inline else => |*algorithm_state| {
                const digest_length = @TypeOf(algorithm_state.*).digest_length;
                assert(out.len == digest_length);
                algorithm_state.final(out[0..digest_length]);
            },
        }
    }

    //
    // Returns an independent copy of the state, so the caller can finish the
    // original and the copy with different tails. node:crypto's Hash.copy and
    // the HMAC construction both fork a state this way.
    //
    pub fn copy(self: *const Hasher) Hasher {
        assert(@intFromEnum(self.algorithm) == @intFromEnum(self.state));
        assert(hash_block_length(self.algorithm) <= 168);
        return self.*;
    }
};

//
// Hashes one complete message into out in a single call, for callers that
// hold the whole message at once. The length rules for out match
// Hasher.final: the digest length, or any positive length for SHAKE.
//
pub fn hash_once(algorithm: HashAlgorithm, data: []const u8, out: []u8) void {
    assert(out.len > 0 or algorithm == .shake128 or algorithm == .shake256);
    assert(hash_digest_length(algorithm) >= 16);
    var hasher = Hasher.init(algorithm);
    hasher.update(data);
    hasher.final(out);
    assert(@intFromEnum(hasher.algorithm) == @intFromEnum(algorithm));
}

//
// Holds a streaming HMAC state for any hash algorithm except the SHAKE
// pair, which OpenSSL refuses for HMAC and Node.js therefore rejects in
// createHmac. The state is two hash states: the inner state init feeds the
// key padded with the inner pad byte, and the outer state init prepares with
// the outer pad byte so final only has to feed it the inner digest.
//
pub const Hmac = struct {
    //
    // The hash algorithm the MAC is built on, fixed at init.
    //
    algorithm: HashAlgorithm,
    //
    // The inner hash state, already fed the inner-padded key block and then
    // every message byte update takes.
    //
    inner: Hasher,
    //
    // The outer hash state, already fed the outer-padded key block and
    // waiting for the inner digest at final.
    //
    outer: Hasher,

    //
    // Creates an HMAC state from a key of any length: a key longer than the
    // hash block length is hashed down to the digest length first, and a
    // shorter key is padded with zero bytes to the block length, as RFC 2104
    // defines. The algorithm must not be a SHAKE algorithm.
    //
    pub fn init(algorithm: HashAlgorithm, key: []const u8) Hmac {
        assert(algorithm != .shake128);
        assert(algorithm != .shake256);
        const block_length = hash_block_length(algorithm);
        var key_block = [_]u8{0} ** 168;
        if (key.len > block_length) {
            const digest_length = hash_digest_length(algorithm);
            hash_once(algorithm, key, key_block[0..digest_length]);
        } else {
            @memcpy(key_block[0..key.len], key);
        }
        var inner_pad = [_]u8{0} ** 168;
        var outer_pad = [_]u8{0} ** 168;
        for (0..block_length) |index| {
            inner_pad[index] = key_block[index] ^ 0x36;
            outer_pad[index] = key_block[index] ^ 0x5c;
        }
        var inner = Hasher.init(algorithm);
        inner.update(inner_pad[0..block_length]);
        var outer = Hasher.init(algorithm);
        outer.update(outer_pad[0..block_length]);
        std.crypto.secureZero(u8, &key_block);
        std.crypto.secureZero(u8, &inner_pad);
        std.crypto.secureZero(u8, &outer_pad);
        assert(inner.algorithm == algorithm);
        assert(outer.algorithm == algorithm);
        return Hmac{
            .algorithm = algorithm,
            .inner = inner,
            .outer = outer,
        };
    }

    //
    // Feeds message bytes into the inner hash state. Calls may split the
    // message at any boundary, matching how node:crypto's Hmac.update takes
    // chunks from a stream.
    //
    pub fn update(self: *Hmac, data: []const u8) void {
        assert(self.inner.algorithm == self.algorithm);
        assert(self.outer.algorithm == self.algorithm);
        self.inner.update(data);
    }

    //
    // Writes the MAC of every byte update has taken into out, whose length
    // is the digest length of the algorithm, and spends the state.
    //
    pub fn final(self: *Hmac, out: []u8) void {
        assert(out.len == hash_digest_length(self.algorithm));
        assert(self.inner.algorithm == self.algorithm);
        var inner_digest = [_]u8{0} ** 64;
        const digest_length = hash_digest_length(self.algorithm);
        self.inner.final(inner_digest[0..digest_length]);
        self.outer.update(inner_digest[0..digest_length]);
        self.outer.final(out);
        std.crypto.secureZero(u8, &inner_digest);
    }
};

//
// Computes the HMAC of one complete message into out in a single call, for
// callers that hold the whole message at once. The length of out is the
// digest length of the algorithm.
//
pub fn hmac_once(
    algorithm: HashAlgorithm,
    key: []const u8,
    data: []const u8,
    out: []u8,
) void {
    assert(algorithm != .shake128);
    assert(out.len == hash_digest_length(algorithm));
    var hmac = Hmac.init(algorithm, key);
    hmac.update(data);
    hmac.final(out);
    assert(hmac.algorithm == algorithm);
}

//
// Derives key bytes from a password and a salt with PBKDF2, as RFC 8018
// defines it, writing exactly out.len bytes. The iteration count is at
// least one and out holds at least one byte; the node:crypto layer checks
// the ranges a program may pass before calling. The algorithm must not be a
// SHAKE algorithm, which Node.js rejects for pbkdf2.
//
pub fn pbkdf2(
    algorithm: HashAlgorithm,
    password: []const u8,
    salt: []const u8,
    iterations: u32,
    out: []u8,
) void {
    assert(iterations >= 1);
    assert(out.len > 0);
    assert(algorithm != .shake128);
    assert(algorithm != .shake256);
    const digest_length = hash_digest_length(algorithm);
    var block_index: u32 = 1;
    var written: usize = 0;
    while (written < out.len) {
        var index_bytes: [4]u8 = undefined;
        std.mem.writeInt(u32, &index_bytes, block_index, .big);
        var current = [_]u8{0} ** 64;
        var hmac = Hmac.init(algorithm, password);
        hmac.update(salt);
        hmac.update(&index_bytes);
        hmac.final(current[0..digest_length]);
        var accumulated = current;
        var round: u32 = 1;
        while (round < iterations) : (round += 1) {
            var next = [_]u8{0} ** 64;
            hmac_once(
                algorithm,
                password,
                current[0..digest_length],
                next[0..digest_length],
            );
            current = next;
            for (0..digest_length) |index| {
                accumulated[index] ^= current[index];
            }
        }
        const wanted = @min(digest_length, out.len - written);
        @memcpy(out[written..][0..wanted], accumulated[0..wanted]);
        std.crypto.secureZero(u8, &current);
        std.crypto.secureZero(u8, &accumulated);
        written += wanted;
        block_index += 1;
    }
    assert(written == out.len);
    assert(block_index >= 2);
}

//
// Derives key bytes with HKDF, as RFC 5869 defines it: extracts a
// pseudorandom key from the input keying material with the salt, then
// expands it with the info string into exactly out.len bytes. An empty salt
// means a salt of zero bytes at the digest length, which is the substitution
// Node.js makes when a program passes an empty salt to hkdf. The output
// length is at most 255 digest lengths, the limit the expand step's one-byte
// counter sets.
//
pub fn hkdf(
    algorithm: HashAlgorithm,
    input_keying_material: []const u8,
    salt: []const u8,
    info: []const u8,
    out: []u8,
) void {
    assert(out.len > 0);
    assert(algorithm != .shake128);
    assert(algorithm != .shake256);
    const digest_length = hash_digest_length(algorithm);
    assert(out.len <= 255 * digest_length);
    var zero_salt = [_]u8{0} ** 64;
    var extract_key: []const u8 = salt;
    if (salt.len == 0) {
        extract_key = zero_salt[0..digest_length];
    }
    var pseudorandom_key = [_]u8{0} ** 64;
    hmac_once(
        algorithm,
        extract_key,
        input_keying_material,
        pseudorandom_key[0..digest_length],
    );
    var previous = [_]u8{0} ** 64;
    var previous_length: usize = 0;
    var written: usize = 0;
    var counter: u8 = 1;
    while (written < out.len) {
        var current = [_]u8{0} ** 64;
        var hmac = Hmac.init(algorithm, pseudorandom_key[0..digest_length]);
        hmac.update(previous[0..previous_length]);
        hmac.update(info);
        hmac.update(&[_]u8{counter});
        hmac.final(current[0..digest_length]);
        const wanted = @min(digest_length, out.len - written);
        @memcpy(out[written..][0..wanted], current[0..wanted]);
        previous = current;
        previous_length = digest_length;
        written += wanted;
        counter += 1;
    }
    std.crypto.secureZero(u8, &pseudorandom_key);
    std.crypto.secureZero(u8, &previous);
    assert(written == out.len);
    assert(counter >= 2);
}

//
// Names the ways scrypt can refuse to run: the parameters fall outside the
// ranges RFC 7914 and the memory bound below allow, or the allocator cannot
// supply the working memory. The node:crypto layer turns the first into the
// error Node.js reports for invalid scrypt parameters.
//
pub const ScryptError = error{
    InvalidParameters,
    OutOfMemory,
};
//
// The three Argon2 variants node's argon2 functions take, as OpenSSL's ARGON2D, ARGON2I and
// ARGON2ID key derivations name them.
//
pub const Argon2Type = enum { argon2d, argon2i, argon2id };

//
// Fills `out` with the Argon2 tag of `password` and `salt` (the nonce), with `lanes` lanes,
// `memory` kibibytes of memory, `passes` passes and the optional `secret` and associated data
// `ad`, as node's Argon2Job asks OpenSSL's ARGON2 key derivation for, version 0x13. node checks
// the sizes first: a tag of at least 4 bytes, a salt of at least 8 bytes, at least one lane and one
// pass, and at least 8 kibibytes for each lane. The working memory comes from gpa.
//
pub fn argon2(
    gpa: Allocator,
    out: []u8,
    password: []const u8,
    salt: []const u8,
    lanes: u24,
    memory: u32,
    passes: u32,
    secret: []const u8,
    ad: []const u8,
    variant: Argon2Type,
) error{ OutOfMemory, WeakParameters, OutputTooLong, Canceled }!void {
    assert(out.len >= 4);
    const mode: std.crypto.pwhash.argon2.Mode = switch (variant) {
        .argon2d => .argon2d,
        .argon2i => .argon2i,
        .argon2id => .argon2id,
    };
    // std.crypto's Argon2 runs its lanes on an Io; the failing Io runs each lane's work where it
    // is asked for, one after another, as the single-threaded runtime must.
    std.crypto.pwhash.argon2.kdf(gpa, out, password, salt, .{
        .t = passes,
        .m = memory,
        .p = lanes,
        .secret = if (secret.len > 0) secret else null,
        .ad = if (ad.len > 0) ad else null,
    }, mode, std.Io.failing) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.WeakParameters => return error.WeakParameters,
        error.OutputTooLong => return error.OutputTooLong,
        error.Canceled => return error.Canceled,
        else => return error.WeakParameters,
    };
}


//
// Derives key bytes from a password and a salt with scrypt, as RFC 7914
// defines it, writing exactly out.len bytes. The cost parameter n is a power
// of two above one, the block size parameter r and the parallelisation
// parameter p are at least one, and the working memory the parameters demand
// stays below two gibibytes, a bound that keeps a program's parameters from
// asking the allocator for an unbounded amount while covering every parameter
// set Node.js accepts under its default memory limit many times over. All
// working memory comes from gpa and is freed before the function returns, on
// the error paths as well as the success path.
//
pub fn scrypt(
    gpa: Allocator,
    password: []const u8,
    salt: []const u8,
    n: u64,
    r: u32,
    p: u32,
    out: []u8,
) ScryptError!void {
    assert(out.len > 0);
    assert(r <= 1024 * 1024);
    if (n <= 1 or (n & (n - 1)) != 0) {
        return error.InvalidParameters;
    }
    if (r == 0 or p == 0) {
        return error.InvalidParameters;
    }
    if (n > (@as(u64, 1) << 24)) {
        return error.InvalidParameters;
    }
    const block_bytes: u64 = 128 * @as(u64, r);
    const parallel_limit: u64 = ((@as(u64, 0xffffffff) * 32) / block_bytes);
    if (p > parallel_limit) {
        return error.InvalidParameters;
    }
    const memory_bytes = block_bytes * (n + p + 2);
    if (memory_bytes > (@as(u64, 1) << 31)) {
        return error.InvalidParameters;
    }
    const chunk_bytes: usize = @intCast(block_bytes);
    const total_bytes: usize = @intCast(memory_bytes);

    const working = try gpa.alloc(u8, total_bytes);
    defer gpa.free(working);
    const chunks = working[0 .. chunk_bytes * p];
    const stored = working[chunk_bytes * p ..][0 .. chunk_bytes * @as(usize, @intCast(n))];
    const scratch = working[chunk_bytes * (p + @as(usize, @intCast(n))) ..];

    pbkdf2(.sha256, password, salt, 1, chunks);
    for (0..p) |chunk_index| {
        const chunk = chunks[chunk_index * chunk_bytes ..][0..chunk_bytes];
        scrypt_romix(chunk, stored, scratch, n, r);
    }
    pbkdf2(.sha256, password, chunks, 1, out);
    std.crypto.secureZero(u8, working);
    assert(memory_bytes >= block_bytes * 4);
    assert(total_bytes == working.len);
}

//
// Runs ROMix on one 128*r-byte chunk in place: fills the stored array with n
// successive BlockMix results, then mixes the chunk with stored entries the
// chunk itself selects, as RFC 7914 defines. scrypt calls it once per chunk.
// The scratch slice holds the two BlockMix working buffers, 256*r bytes.
//
pub fn scrypt_romix(
    chunk: []u8,
    stored: []u8,
    scratch: []u8,
    n: u64,
    r: u32,
) void {
    assert(chunk.len == 128 * @as(usize, r));
    assert(scratch.len >= 256 * @as(usize, r));
    assert(stored.len >= chunk.len * @as(usize, @intCast(n)));
    for (0..@as(usize, @intCast(n))) |index| {
        @memcpy(stored[index * chunk.len ..][0..chunk.len], chunk);
        scrypt_block_mix(chunk, scratch, r);
    }
    for (0..@as(usize, @intCast(n))) |_| {
        const last_block = chunk[chunk.len - 64 ..][0..8];
        const selected = std.mem.readInt(u64, last_block, .little) & (n - 1);
        const stored_chunk = stored[@as(usize, @intCast(selected)) * chunk.len ..];
        for (chunk, stored_chunk[0..chunk.len]) |*byte, stored_byte| {
            byte.* ^= stored_byte;
        }
        scrypt_block_mix(chunk, scratch, r);
    }
    assert(n >= 2);
    assert((n & (n - 1)) == 0);
}

//
// Runs BlockMix on one 128*r-byte chunk in place: chains the Salsa20/8 core
// through the chunk's 2*r 64-byte blocks and writes the results back with the
// even-indexed blocks first, as RFC 7914 defines. The scratch slice holds
// the output blocks while they are built, 128*r bytes of its 256*r.
//
pub fn scrypt_block_mix(chunk: []u8, scratch: []u8, r: u32) void {
    assert(chunk.len == 128 * @as(usize, r));
    assert(scratch.len >= 256 * @as(usize, r));
    const block_count: usize = 2 * @as(usize, r);
    const output = scratch[0..chunk.len];
    var current: [64]u8 = undefined;
    @memcpy(&current, chunk[(block_count - 1) * 64 ..][0..64]);
    for (0..block_count) |index| {
        for (&current, chunk[index * 64 ..][0..64]) |*byte, chunk_byte| {
            byte.* ^= chunk_byte;
        }
        scrypt_salsa20_8(&current);
        @memcpy(output[index * 64 ..][0..64], &current);
    }
    for (0..r) |index| {
        @memcpy(chunk[index * 64 ..][0..64], output[(2 * index) * 64 ..][0..64]);
        @memcpy(
            chunk[(@as(usize, r) + index) * 64 ..][0..64],
            output[(2 * index + 1) * 64 ..][0..64],
        );
    }
    std.crypto.secureZero(u8, &current);
    assert(block_count >= 2);
    assert(output.len == chunk.len);
}

//
// Runs the Salsa20/8 core on one 64-byte block in place: four double rounds
// of the Salsa20 quarter-round over the sixteen little-endian words, then the
// original words added back, as RFC 7914 defines the core scrypt mixes with.
//
pub fn scrypt_salsa20_8(block: *[64]u8) void {
    assert(block.len == 64);
    assert(@sizeOf(u32) == 4);
    var words: [16]u32 = undefined;
    var original: [16]u32 = undefined;
    for (&words, 0..) |*word, index| {
        word.* = std.mem.readInt(u32, block[index * 4 ..][0..4], .little);
        original[index] = word.*;
    }
    for (0..4) |_| {
        scrypt_quarter_round(&words, 0, 4, 8, 12);
        scrypt_quarter_round(&words, 5, 9, 13, 1);
        scrypt_quarter_round(&words, 10, 14, 2, 6);
        scrypt_quarter_round(&words, 15, 3, 7, 11);
        scrypt_quarter_round(&words, 0, 1, 2, 3);
        scrypt_quarter_round(&words, 5, 6, 7, 4);
        scrypt_quarter_round(&words, 10, 11, 8, 9);
        scrypt_quarter_round(&words, 15, 12, 13, 14);
    }
    for (&words, 0..) |*word, index| {
        word.* +%= original[index];
        std.mem.writeInt(u32, block[index * 4 ..][0..4], word.*, .little);
    }
    assert(words.len == 16);
}

//
// Runs one Salsa20 quarter-round on four of the sixteen working words,
// updating them in place. scrypt_salsa20_8 calls it eight times per double
// round with the index sets the column and row steps define.
//
pub fn scrypt_quarter_round(
    words: *[16]u32,
    first: u32,
    second: u32,
    third: u32,
    fourth: u32,
) void {
    assert(first < 16);
    assert(second < 16);
    assert(third < 16);
    assert(fourth < 16);
    words[second] ^= std.math.rotl(u32, words[first] +% words[fourth], 7);
    words[third] ^= std.math.rotl(u32, words[second] +% words[first], 9);
    words[fourth] ^= std.math.rotl(u32, words[third] +% words[second], 13);
    words[first] ^= std.math.rotl(u32, words[fourth] +% words[third], 18);
    assert(words.len == 16);
}

//
// Names the three AES key sizes Node.js offers, so a caller passes the size
// it derived from a cipher name and the key length check has one place to
// live. AES-128 and AES-256 run on std.crypto; AES-192 runs on the software
// implementation below because std.crypto provides no 192-bit form.
//
pub const AesKeyBits = enum {
    bits128,
    bits192,
    bits256,
};

//
// Returns the key length in bytes an AES key size requires, for checking a
// key a program passes against the cipher name it chose.
//
pub fn aes_key_length(bits: AesKeyBits) u32 {
    assert(@intFromEnum(bits) <= 2);
    assert(std.crypto.core.aes.Aes128.key_bits == 128);
    const length: u32 = switch (bits) {
        .bits128 => 16,
        .bits192 => 24,
        .bits256 => 32,
    };
    assert(length >= 16);
    assert(length <= 32);
    return length;
}

//
// Converts a key length in bytes into the AES key size it belongs to, or
// null when the length is none of 16, 24 and 32. The Cipher type uses it to
// derive the key size from the key a caller passes, since Node.js cipher
// names fix the size and the key must match it.
//
pub fn aes_key_bits_from_length(length: u32) ?AesKeyBits {
    assert(length <= 1024);
    assert(aes_key_length(.bits256) == 32);
    const bits: ?AesKeyBits = switch (length) {
        16 => .bits128,
        24 => .bits192,
        32 => .bits256,
        else => null,
    };
    if (bits) |found| {
        assert(aes_key_length(found) == length);
    }
    return bits;
}

//
// Encrypts one 16-byte block with AES under a key of the given size, writing
// the ciphertext block into out. Every AES mode in the Cipher type builds on
// this and aes_decrypt_block, and the in and out blocks may be the same
// memory.
//
pub fn aes_encrypt_block(
    bits: AesKeyBits,
    key: []const u8,
    input: *const [16]u8,
    out: *[16]u8,
) void {
    assert(key.len == aes_key_length(bits));
    assert(input.len == out.len);
    switch (bits) {
        .bits128 => {
            const context = std.crypto.core.aes.Aes128.initEnc(key[0..16].*);
            context.encrypt(out, input);
        },
        .bits192 => aes192_encrypt_block(key[0..24], input, out),
        .bits256 => {
            const context = std.crypto.core.aes.Aes256.initEnc(key[0..32].*);
            context.encrypt(out, input);
        },
    }
    assert(out.len == 16);
}

//
// Decrypts one 16-byte block with AES under a key of the given size, writing
// the recovered block into out. The in and out blocks may be the same
// memory.
//
pub fn aes_decrypt_block(
    bits: AesKeyBits,
    key: []const u8,
    input: *const [16]u8,
    out: *[16]u8,
) void {
    assert(key.len == aes_key_length(bits));
    assert(input.len == out.len);
    switch (bits) {
        .bits128 => {
            const context = std.crypto.core.aes.Aes128.initDec(key[0..16].*);
            context.decrypt(out, input);
        },
        .bits192 => aes192_decrypt_block(key[0..24], input, out),
        .bits256 => {
            const context = std.crypto.core.aes.Aes256.initDec(key[0..32].*);
            context.decrypt(out, input);
        },
    }
    assert(out.len == 16);
}

//
// Holds the AES substitution table, computed at compile time from the
// multiplicative inverse in the AES field and the affine transform FIPS 197
// defines, so the AES-192 implementation carries no 256-entry table literal
// to mistype.
//
pub const aes_sbox: [256]u8 = aes_build_sbox();

//
// Holds the inverse AES substitution table, computed at compile time by
// inverting aes_sbox entry by entry, for the AES-192 decryption rounds.
//
pub const aes_inverse_sbox: [256]u8 = aes_build_inverse_sbox();

//
// Builds the AES substitution table at compile time: each entry is the
// multiplicative inverse of its index in the field with reduction polynomial
// x^8 + x^4 + x^3 + x + 1, passed through the affine transform. The zero
// entry maps through the transform alone, as FIPS 197 defines.
//
pub fn aes_build_sbox() [256]u8 {
    @setEvalBranchQuota(100000);
    assert(aes_gf_multiply(0x57, 0x83) == 0xc1);
    assert(aes_gf_multiply(0x53, 0xca) == 1);
    var table: [256]u8 = undefined;
    for (&table, 0..) |*entry, index| {
        const value: u8 = @intCast(index);
        var inverse: u8 = 0;
        if (value != 0) {
            inverse = aes_gf_power(value, 254);
        }
        entry.* = inverse ^
            std.math.rotl(u8, inverse, 1) ^
            std.math.rotl(u8, inverse, 2) ^
            std.math.rotl(u8, inverse, 3) ^
            std.math.rotl(u8, inverse, 4) ^
            0x63;
    }
    assert(table[0] == 0x63);
    assert(table[0x53] == 0xed);
    return table;
}

//
// Builds the inverse AES substitution table at compile time by recording,
// for each substitution table entry, the index that produced it.
//
pub fn aes_build_inverse_sbox() [256]u8 {
    @setEvalBranchQuota(10000);
    assert(aes_sbox[0] == 0x63);
    assert(aes_sbox[255] == 0x16);
    var table: [256]u8 = undefined;
    for (aes_sbox, 0..) |entry, index| {
        table[entry] = @intCast(index);
    }
    assert(table[0x63] == 0);
    assert(table[0xed] == 0x53);
    return table;
}

//
// Multiplies two elements of the AES field, reducing the product by the
// field polynomial. The substitution table builder and the AES-192 column
// mixing both build on it.
//
pub fn aes_gf_multiply(first: u8, second: u8) u8 {
    assert(first <= 0xff);
    assert(second <= 0xff);
    var product: u8 = 0;
    var multiplicand = first;
    var multiplier = second;
    for (0..8) |_| {
        if ((multiplier & 1) != 0) {
            product ^= multiplicand;
        }
        const high_bit = multiplicand & 0x80;
        multiplicand <<= 1;
        if (high_bit != 0) {
            multiplicand ^= 0x1b;
        }
        multiplier >>= 1;
    }
    if (first == 0 or second == 0) {
        assert(product == 0);
    }
    return product;
}

//
// Raises an element of the AES field to a power by repeated squaring. The
// substitution table builder uses the 254th power as the multiplicative
// inverse of every non-zero element.
//
pub fn aes_gf_power(base: u8, exponent: u32) u8 {
    assert(base != 0);
    assert(exponent <= 254);
    var result: u8 = 1;
    var factor = base;
    var remaining = exponent;
    while (remaining > 0) {
        if ((remaining & 1) != 0) {
            result = aes_gf_multiply(result, factor);
        }
        factor = aes_gf_multiply(factor, factor);
        remaining >>= 1;
    }
    assert(result != 0);
    return result;
}

//
// Expands a 24-byte AES-192 key into the thirteen round keys its twelve
// rounds take, following the key schedule FIPS 197 defines for a six-word
// key. aes192_encrypt_block and aes192_decrypt_block call it per block; the
// expansion is 52 words, small beside the block work around it.
//
pub fn aes192_expand_key(key: *const [24]u8) [13][16]u8 {
    assert(key.len == 24);
    assert(aes_sbox[0] == 0x63);
    var words: [52][4]u8 = undefined;
    for (0..6) |index| {
        @memcpy(&words[index], key[index * 4 ..][0..4]);
    }
    const round_constants = [8]u8{ 0x01, 0x02, 0x04, 0x08, 0x10, 0x20, 0x40, 0x80 };
    for (6..52) |index| {
        var temporary = words[index - 1];
        if (index % 6 == 0) {
            temporary = [4]u8{
                aes_sbox[temporary[1]] ^ round_constants[index / 6 - 1],
                aes_sbox[temporary[2]],
                aes_sbox[temporary[3]],
                aes_sbox[temporary[0]],
            };
        }
        for (0..4) |byte_index| {
            words[index][byte_index] = words[index - 6][byte_index] ^ temporary[byte_index];
        }
    }
    var round_keys: [13][16]u8 = undefined;
    for (&round_keys, 0..) |*round_key, round| {
        for (0..4) |word_index| {
            @memcpy(
                round_key[word_index * 4 ..][0..4],
                &words[round * 4 + word_index],
            );
        }
    }
    assert(round_keys.len == 13);
    assert(words.len == 52);
    return round_keys;
}

//
// Encrypts one 16-byte block with AES-192, running the twelve rounds FIPS
// 197 defines over a column-major state. aes_encrypt_block calls it for the
// 192-bit key size std.crypto does not provide.
//
pub fn aes192_encrypt_block(
    key: *const [24]u8,
    input: *const [16]u8,
    out: *[16]u8,
) void {
    assert(key.len == 24);
    assert(input.len == out.len);
    const round_keys = aes192_expand_key(key);
    var state = input.*;
    aes192_add_round_key(&state, &round_keys[0]);
    for (1..12) |round| {
        aes192_substitute_bytes(&state, &aes_sbox);
        aes192_shift_rows(&state);
        aes192_mix_columns(&state);
        aes192_add_round_key(&state, &round_keys[round]);
    }
    aes192_substitute_bytes(&state, &aes_sbox);
    aes192_shift_rows(&state);
    aes192_add_round_key(&state, &round_keys[12]);
    out.* = state;
    assert(out.len == 16);
}

//
// Decrypts one 16-byte block with AES-192, running the inverse rounds FIPS
// 197 defines. aes_decrypt_block calls it for the 192-bit key size
// std.crypto does not provide.
//
pub fn aes192_decrypt_block(
    key: *const [24]u8,
    input: *const [16]u8,
    out: *[16]u8,
) void {
    assert(key.len == 24);
    assert(input.len == out.len);
    const round_keys = aes192_expand_key(key);
    var state = input.*;
    aes192_add_round_key(&state, &round_keys[12]);
    var round: usize = 11;
    while (round >= 1) : (round -= 1) {
        aes192_inverse_shift_rows(&state);
        aes192_substitute_bytes(&state, &aes_inverse_sbox);
        aes192_add_round_key(&state, &round_keys[round]);
        aes192_inverse_mix_columns(&state);
        if (round == 1) {
            break;
        }
    }
    aes192_inverse_shift_rows(&state);
    aes192_substitute_bytes(&state, &aes_inverse_sbox);
    aes192_add_round_key(&state, &round_keys[0]);
    out.* = state;
    assert(out.len == 16);
}

//
// Exclusive-ors a round key into an AES state in place, the AddRoundKey step
// every AES-192 round starts or ends with.
//
pub fn aes192_add_round_key(state: *[16]u8, round_key: *const [16]u8) void {
    assert(state.len == 16);
    assert(round_key.len == 16);
    for (state, round_key) |*byte, key_byte| {
        byte.* ^= key_byte;
    }
    assert(state.len == round_key.len);
}

//
// Replaces every byte of an AES state through a substitution table in
// place, the SubBytes step of an encryption round or the InvSubBytes step of
// a decryption round, depending on the table the caller passes.
//
pub fn aes192_substitute_bytes(state: *[16]u8, table: *const [256]u8) void {
    assert(state.len == 16);
    assert(table.len == 256);
    for (state) |*byte| {
        byte.* = table[byte.*];
    }
    assert(state.len == 16);
}

//
// Rotates each row of the column-major AES state left by its row index in
// place, the ShiftRows step of an AES-192 encryption round.
//
pub fn aes192_shift_rows(state: *[16]u8) void {
    assert(state.len == 16);
    assert(aes_sbox.len == 256);
    const before = state.*;
    for (0..4) |row| {
        for (0..4) |column| {
            state[column * 4 + row] = before[((column + row) % 4) * 4 + row];
        }
    }
    assert(state.len == before.len);
}

//
// Rotates each row of the column-major AES state right by its row index in
// place, undoing aes192_shift_rows in an AES-192 decryption round.
//
pub fn aes192_inverse_shift_rows(state: *[16]u8) void {
    assert(state.len == 16);
    assert(aes_inverse_sbox.len == 256);
    const before = state.*;
    for (0..4) |row| {
        for (0..4) |column| {
            state[column * 4 + row] = before[((column + 4 - row) % 4) * 4 + row];
        }
    }
    assert(state.len == before.len);
}

//
// Mixes each column of the AES state with the fixed polynomial FIPS 197
// defines, in place, the MixColumns step of an AES-192 encryption round.
//
pub fn aes192_mix_columns(state: *[16]u8) void {
    assert(state.len == 16);
    assert(aes_gf_multiply(2, 0x80) == 0x1b);
    const before = state.*;
    for (0..4) |column| {
        const base = column * 4;
        state[base + 0] = aes_gf_multiply(2, before[base + 0]) ^
            aes_gf_multiply(3, before[base + 1]) ^
            before[base + 2] ^
            before[base + 3];
        state[base + 1] = before[base + 0] ^
            aes_gf_multiply(2, before[base + 1]) ^
            aes_gf_multiply(3, before[base + 2]) ^
            before[base + 3];
        state[base + 2] = before[base + 0] ^
            before[base + 1] ^
            aes_gf_multiply(2, before[base + 2]) ^
            aes_gf_multiply(3, before[base + 3]);
        state[base + 3] = aes_gf_multiply(3, before[base + 0]) ^
            before[base + 1] ^
            before[base + 2] ^
            aes_gf_multiply(2, before[base + 3]);
    }
    assert(state.len == before.len);
}

//
// Mixes each column of the AES state with the inverse polynomial FIPS 197
// defines, in place, undoing aes192_mix_columns in an AES-192 decryption
// round.
//
pub fn aes192_inverse_mix_columns(state: *[16]u8) void {
    assert(state.len == 16);
    assert(aes_gf_multiply(14, 1) == 14);
    const before = state.*;
    for (0..4) |column| {
        const base = column * 4;
        state[base + 0] = aes_gf_multiply(14, before[base + 0]) ^
            aes_gf_multiply(11, before[base + 1]) ^
            aes_gf_multiply(13, before[base + 2]) ^
            aes_gf_multiply(9, before[base + 3]);
        state[base + 1] = aes_gf_multiply(9, before[base + 0]) ^
            aes_gf_multiply(14, before[base + 1]) ^
            aes_gf_multiply(11, before[base + 2]) ^
            aes_gf_multiply(13, before[base + 3]);
        state[base + 2] = aes_gf_multiply(13, before[base + 0]) ^
            aes_gf_multiply(9, before[base + 1]) ^
            aes_gf_multiply(14, before[base + 2]) ^
            aes_gf_multiply(11, before[base + 3]);
        state[base + 3] = aes_gf_multiply(11, before[base + 0]) ^
            aes_gf_multiply(13, before[base + 1]) ^
            aes_gf_multiply(9, before[base + 2]) ^
            aes_gf_multiply(14, before[base + 3]);
    }
    assert(state.len == before.len);
}

//
// Holds a growable byte buffer the Cipher type uses to accumulate the
// associated data and message bytes AES-CCM needs whole at final time. It is
// a small explicit buffer rather than a general list type because the
// allocator is passed to each call that can grow it and the owner frees it
// through deinit with the same allocator.
//
pub const ByteBuffer = struct {
    //
    // The allocated storage, whose length is the capacity. An empty slice
    // means no allocation has happened yet.
    //
    storage: []u8,
    //
    // The count of valid bytes at the start of storage.
    //
    length: u64,

    //
    // Creates an empty buffer that has allocated no storage yet.
    //
    pub fn init() ByteBuffer {
        assert(@sizeOf(u64) == 8);
        assert(@sizeOf([]u8) >= 16);
        return ByteBuffer{
            .storage = &[_]u8{},
            .length = 0,
        };
    }

    //
    // Appends bytes to the buffer, growing the storage through gpa when the
    // current capacity cannot hold them. Growth at least doubles the
    // capacity, so appending a stream in chunks stays linear overall.
    //
    pub fn append(self: *ByteBuffer, gpa: Allocator, appended: []const u8) !void {
        assert(self.length <= self.storage.len);
        assert(appended.len <= 1024 * 1024 * 1024);
        const needed = self.length + appended.len;
        if (needed > self.storage.len) {
            var new_capacity: u64 = @max(needed, 64);
            if (self.storage.len > 0) {
                new_capacity = @max(new_capacity, self.storage.len * 2);
            }
            const new_storage = try gpa.alloc(u8, @intCast(new_capacity));
            @memcpy(new_storage[0..@intCast(self.length)], self.bytes());
            if (self.storage.len > 0) {
                std.crypto.secureZero(u8, self.storage);
                gpa.free(self.storage);
            }
            self.storage = new_storage;
        }
        @memcpy(self.storage[@intCast(self.length)..][0..appended.len], appended);
        self.length = needed;
        assert(self.length <= self.storage.len);
    }

    //
    // Returns the valid bytes of the buffer as a slice the caller borrows
    // until the next append or deinit.
    //
    pub fn bytes(self: *const ByteBuffer) []u8 {
        assert(self.length <= self.storage.len);
        assert(self.storage.len > 0 or self.length == 0);
        return self.storage[0..@intCast(self.length)];
    }

    //
    // Frees the storage through the allocator that grew it and zeroes the
    // contents first, since the buffer can hold message bytes. The buffer is
    // empty and reusable afterwards.
    //
    pub fn deinit(self: *ByteBuffer, gpa: Allocator) void {
        assert(self.length <= self.storage.len);
        assert(@sizeOf(u64) == 8);
        if (self.storage.len > 0) {
            std.crypto.secureZero(u8, self.storage);
            gpa.free(self.storage);
        }
        self.storage = &[_]u8{};
        self.length = 0;
    }
};

//
// Names every cipher mode node:crypto offers that this file implements: the
// AES modes at each key size, and the two ChaCha20 forms. The AES key size
// comes from the key length a caller passes to Cipher.init_encrypt or
// Cipher.init_decrypt, matching how Node.js cipher names pair a mode with a
// key size the key must match.
//
pub const CipherMode = enum {
    ecb,
    cbc,
    ctr,
    cfb,
    cfb8,
    cfb1,
    ofb,
    gcm,
    ccm,
    chacha20_poly1305,
    chacha20,
};

//
// Names the ways a Cipher can refuse to start or finish: a key, initial
// vector or tag length the mode does not accept, padding that does not check
// out at the end of a block-mode decryption, an authentication tag that does
// not match, a declared message length the data does not match, a call in an
// order the mode forbids, or the allocator failing while AES-CCM buffers its
// message. The node:crypto layer turns each into the error Node.js reports.
//
pub const CipherError = error{
    InvalidKeyLength,
    InvalidIvLength,
    InvalidTagLength,
    InvalidPadding,
    InvalidLength,
    InvalidState,
    AuthenticationFailed,
    OutOfMemory,
};

//
// Returns whether a cipher mode is one of the AES modes, which take a 16, 24
// or 32 byte key, rather than a ChaCha20 form, which takes a 32 byte key.
//
pub fn cipher_mode_is_aes(mode: CipherMode) bool {
    assert(@intFromEnum(mode) <= 10);
    assert(@intFromEnum(CipherMode.chacha20) == 10);
    const result = switch (mode) {
        .chacha20_poly1305, .chacha20 => false,
        else => true,
    };
    assert(result or mode == .chacha20 or mode == .chacha20_poly1305);
    return result;
}

//
// Returns whether a cipher mode authenticates its data and associated data
// with a tag, which is what set_aad, set_auth_tag and auth_tag apply to.
//
pub fn cipher_mode_is_aead(mode: CipherMode) bool {
    assert(@intFromEnum(mode) <= 10);
    assert(@intFromEnum(CipherMode.gcm) == 7);
    const result = switch (mode) {
        .gcm, .ccm, .chacha20_poly1305 => true,
        else => false,
    };
    assert(!result or cipher_mode_is_aes(mode) or mode == .chacha20_poly1305);
    return result;
}

//
// Returns whether a tag length in bytes is one Node.js accepts for an
// authenticated mode: 4, 8 or 12 to 16 for AES-GCM, an even length from 4 to
// 16 for AES-CCM, and 4 to 16 for ChaCha20-Poly1305, whose tag OpenSSL
// truncates to the chosen length. Modes without a tag accept no length.
//
pub fn cipher_tag_length_is_valid(mode: CipherMode, length: u32) bool {
    assert(length <= 1024);
    assert(@intFromEnum(mode) <= 10);
    const result: bool = switch (mode) {
        .gcm => length == 4 or length == 8 or (length >= 12 and length <= 16),
        .ccm => length >= 4 and length <= 16 and length % 2 == 0,
        .chacha20_poly1305 => length >= 4 and length <= 16,
        else => false,
    };
    assert(!result or cipher_mode_is_aead(mode));
    return result;
}

//
// Holds the streaming state of one cipher operation, encryption or
// decryption, in any CipherMode. Update takes input chunks of any size and
// writes the output that is ready; final writes the tail and checks padding
// or the authentication tag. AES-GCM and ChaCha20-Poly1305 stream in
// constant memory, feeding GHASH and Poly1305 as data passes. AES-CCM
// streams its output through its counter mode but buffers the associated
// data and the message bytes in allocated buffers, because its message
// authentication code covers a first block that encodes the total message
// length, which a streaming caller has not declared when the first chunk
// arrives; that buffering is the one place a Cipher allocates, through the
// allocator init takes, and deinit frees it. A Cipher value must not be
// copied after init, because the buffers have one owner.
//
pub const Cipher = struct {
    //
    // The mode this operation runs, fixed at init.
    //
    mode: CipherMode,
    //
    // Whether this operation encrypts, rather than decrypts, fixed at init.
    //
    encrypting: bool,
    //
    // The key bytes, zero-padded past key_length. For AES modes the length
    // selects the key size; for the ChaCha20 forms it is always 32.
    //
    key: [32]u8,
    //
    // The count of valid key bytes in key.
    //
    key_length: u32,
    //
    // The initial vector bytes when they fit in 16 bytes, which every mode
    // except a long AES-GCM initial vector does. AES-CCM reads its nonce
    // from here at final time.
    //
    iv_bytes: [16]u8,
    //
    // The count of initial vector bytes init was given, which for AES-CCM
    // fixes the counter field width and for AES-GCM records a long initial
    // vector the iv_bytes field does not hold whole.
    //
    iv_length: u32,
    //
    // Whether ECB and CBC apply and strip PKCS#7 padding, which Node.js
    // enables by default and setAutoPadding turns off. Other modes ignore
    // the setting.
    //
    auto_padding: bool,
    //
    // The authentication tag length in bytes this operation produces when
    // encrypting or expects when decrypting. It defaults to 16; a caller
    // sets it before final, or set_auth_tag sets it from the tag length when
    // decrypting. final checks it against the lengths the mode accepts.
    //
    tag_length: u32,
    //
    // The authentication tag: the tag final computed when encrypting, or the
    // tag set_auth_tag recorded when decrypting, zero-padded past
    // tag_length.
    //
    tag: [16]u8,
    //
    // The count of associated data bytes set_aad has taken, for the length
    // blocks the authenticated modes finish with.
    //
    aad_length: u64,
    //
    // The count of message bytes update has taken, for the length blocks
    // the authenticated modes finish with.
    //
    data_length: u64,
    //
    // Whether the associated data is closed, which the first update or final
    // call does, after which set_aad is a caller error.
    //
    aad_closed: bool,
    //
    // Whether final has run, after which update and a second final are
    // caller errors and auth_tag may be read.
    //
    finished: bool,
    //
    // Whether deinit has run, so a second call, as the collector's release after an explicit
    // deinit, does nothing.
    //
    deinitialized: bool,
    //
    // Whether an AES-CCM buffer append ran out of memory during set_aad or
    // update, which return no error. final reports it as OutOfMemory and
    // produces no tag, so the failure cannot pass unnoticed.
    //
    allocation_failed: bool,
    //
    // The total message length a caller declared for AES-CCM through
    // set_plaintext_length, matching the plaintextLength option Node.js
    // requires with associated data, or null when none was declared. final
    // checks the data length against it when present.
    //
    plaintext_length: ?u64,
    //
    // The chaining value of the mode: the previous ciphertext block for CBC,
    // the counter block for CTR, AES-GCM and AES-CCM, the shift register for
    // the CFB forms and the feedback block for OFB.
    //
    chain: [16]u8,
    //
    // The ciphertext block being collected while a CFB segment runs, which
    // becomes the shift register when the segment ends.
    //
    feedback: [16]u8,
    //
    // The current keystream block: 16 bytes for the AES stream modes and 64
    // bytes for the ChaCha20 forms.
    //
    keystream: [64]u8,
    //
    // The index of the next keystream byte update will use.
    //
    keystream_offset: u32,
    //
    // The count of valid keystream bytes, zero when the next byte update
    // needs must generate a fresh block first.
    //
    keystream_length: u32,
    //
    // The input bytes of an incomplete block in ECB and CBC, waiting for the
    // rest of the block or for final. Decryption with padding also holds a
    // complete final block here until final strips its padding.
    //
    partial: [16]u8,
    //
    // The count of valid bytes in partial.
    //
    partial_length: u32,
    //
    // The GHASH state of an AES-GCM operation, or null in every other mode.
    //
    ghash_state: ?Ghash,
    //
    // The Poly1305 state of a ChaCha20-Poly1305 operation, or null in every
    // other mode.
    //
    poly1305_state: ?Poly1305,
    //
    // The AES-GCM initial counter block, whose encryption masks the tag at
    // final time. Zero in every other mode.
    //
    gcm_initial_counter: [16]u8,
    //
    // The ChaCha20 block counter of the next keystream block. It starts at
    // one for ChaCha20-Poly1305, whose zeroth block keys Poly1305, and at
    // the counter the initial vector carries for raw ChaCha20.
    //
    chacha_counter: u32,
    //
    // The ChaCha20 nonce, from the initial vector. Zero in AES modes.
    //
    chacha_nonce: [12]u8,
    //
    // The allocator AES-CCM buffers through, recorded at init because set_aad
    // and update grow the buffers and return no error. No other mode
    // allocates, and deinit frees the buffers through it.
    //
    gpa: Allocator,
    //
    // The associated data of an AES-CCM operation, buffered whole because
    // its authentication code starts with a block that encodes the message
    // length. Empty in every other mode.
    //
    aad_buffer: ByteBuffer,
    //
    // The message bytes of an AES-CCM operation, the plaintext in both
    // directions, buffered whole for the authentication code final computes.
    // Empty in every other mode.
    //
    message_buffer: ByteBuffer,

    //
    // Creates a cipher operation that encrypts, checking the key and initial
    // vector lengths against the mode. The allocator is used only by
    // AES-CCM buffering; other modes never allocate. The caller owns the
    // result, must not copy it, and calls deinit when the operation ends.
    //
    pub fn init_encrypt(
        mode: CipherMode,
        key: []const u8,
        iv: []const u8,
        gpa: Allocator,
    ) CipherError!Cipher {
        assert(key.len <= 64);
        assert(iv.len <= 4096);
        return cipher_init(mode, key, iv, gpa, true);
    }

    //
    // Creates a cipher operation that decrypts, checking the key and initial
    // vector lengths against the mode. The allocator is used only by
    // AES-CCM buffering; other modes never allocate. The caller owns the
    // result, must not copy it, and calls deinit when the operation ends.
    //
    pub fn init_decrypt(
        mode: CipherMode,
        key: []const u8,
        iv: []const u8,
        gpa: Allocator,
    ) CipherError!Cipher {
        assert(key.len <= 64);
        assert(iv.len <= 4096);
        return cipher_init(mode, key, iv, gpa, false);
    }

    //
    // Frees the AES-CCM buffers through the allocator init recorded and
    // zeroes the key, tag and chaining state. The caller calls it once the
    // operation ends, whether final succeeded or failed, and uses the Cipher
    // in no way afterwards.
    //
    pub fn deinit(self: *Cipher) void {
        if (self.deinitialized) {
            return;
        }
        self.deinitialized = true;
        assert(self.key_length <= 32);
        assert(self.tag_length <= 16 or !cipher_mode_is_aead(self.mode));
        self.aad_buffer.deinit(self.gpa);
        self.message_buffer.deinit(self.gpa);
        std.crypto.secureZero(u8, &self.key);
        std.crypto.secureZero(u8, &self.tag);
        std.crypto.secureZero(u8, &self.chain);
        std.crypto.secureZero(u8, &self.feedback);
        std.crypto.secureZero(u8, &self.keystream);
        std.crypto.secureZero(u8, &self.partial);
        if (self.ghash_state) |*ghash_state| {
            std.crypto.secureZero(Ghash, ghash_state[0..1]);
        }
        if (self.poly1305_state) |*poly1305_state| {
            std.crypto.secureZero(Poly1305, poly1305_state[0..1]);
        }
        self.finished = true;
    }

    //
    // Frees the Cipher's buffers when the native resource that holds it is released, by the
    // operation's end or by the collector, as deinit does.
    //
    pub fn release_native(self: *Cipher, rt: anytype) void {
        _ = rt;
        self.deinit();
    }

    //
    // Feeds associated data into an authenticated operation, before any
    // update call. Calls concatenate, as repeated setAAD calls do in Node.js.
    // AES-GCM and ChaCha20-Poly1305 absorb the bytes at once; AES-CCM
    // buffers them for final. Calling it in a mode without authentication,
    // or after update, is a caller error.
    //
    pub fn set_aad(self: *Cipher, data: []const u8) void {
        assert(cipher_mode_is_aead(self.mode));
        assert(!self.aad_closed);
        assert(!self.finished);
        self.aad_length += data.len;
        switch (self.mode) {
            .gcm => self.ghash_state.?.update(data),
            .chacha20_poly1305 => self.poly1305_state.?.update(data),
            .ccm => {
                self.aad_buffer.append(self.gpa, data) catch {
                    self.allocation_failed = true;
                };
            },
            else => unreachable,
        }
        assert(self.aad_length >= data.len);
    }

    //
    // Records the authentication tag a decryption must match, and its length
    // as the expected tag length. The caller sets it before final, as
    // Node.js requires setAuthTag before the decipher finishes. A tag length
    // the mode does not accept makes final return InvalidTagLength.
    //
    pub fn set_auth_tag(self: *Cipher, tag: []const u8) void {
        assert(cipher_mode_is_aead(self.mode));
        assert(tag.len >= 1);
        assert(tag.len <= 16);
        assert(!self.finished);
        self.tag = [_]u8{0} ** 16;
        @memcpy(self.tag[0..tag.len], tag);
        self.tag_length = @intCast(tag.len);
        assert(self.tag_length == tag.len);
    }

    //
    // Sets the authentication tag length in bytes an encryption produces,
    // checking it against the lengths Node.js accepts for the mode. A caller
    // may also assign the tag_length field directly before final, in which
    // case final performs the same check.
    //
    pub fn set_tag_length(self: *Cipher, length: u32) CipherError!void {
        assert(length <= 1024);
        assert(!self.finished);
        if (!cipher_tag_length_is_valid(self.mode, length)) {
            return error.InvalidTagLength;
        }
        self.tag_length = length;
        assert(self.tag_length == length);
    }

    //
    // Returns the authentication tag final computed, zero-padded past
    // tag_length, for the caller to slice to tag_length bytes. The caller
    // reads it after a successful final of an encryption, as Node.js
    // requires getAuthTag after the cipher finishes.
    //
    pub fn auth_tag(self: *const Cipher) [16]u8 {
        assert(cipher_mode_is_aead(self.mode));
        assert(self.finished);
        assert(self.tag_length <= 16);
        return self.tag;
    }

    //
    // Turns PKCS#7 padding on or off for ECB and CBC, matching Node.js
    // setAutoPadding. Padding is on by default. Other modes record the
    // setting and ignore it, as OpenSSL does.
    //
    pub fn set_auto_padding(self: *Cipher, enabled: bool) void {
        assert(!self.finished);
        assert(self.key_length <= 32);
        self.auto_padding = enabled;
        assert(self.auto_padding == enabled);
    }

    //
    // Declares the total message length of an AES-CCM operation, matching
    // the plaintextLength option Node.js requires when associated data is
    // set. The buffering design does not need the length to run, so the
    // declaration is a check: final returns InvalidLength when the data
    // length differs from it.
    //
    pub fn set_plaintext_length(self: *Cipher, length: u64) void {
        assert(self.mode == .ccm);
        assert(!self.finished);
        assert(self.data_length == 0);
        self.plaintext_length = length;
        assert(self.plaintext_length.? == length);
    }

    //
    // Transforms one chunk of input and writes the output that is ready into
    // out, returning the count of bytes written. The capacity of out is at
    // least the input length plus 32 bytes, which covers a block a previous
    // chunk left buffered. ECB and CBC may write less than the input length
    // while a partial block accumulates, and CBC and ECB decryption with
    // padding holds the last block back for final; every other mode writes
    // exactly the input length. The input and output may overlap only when
    // they start at the same address.
    //
    pub fn update(self: *Cipher, input: []const u8, out: []u8) usize {
        assert(!self.finished);
        assert(out.len >= input.len + 32 or input.len == 0);
        return cipher_update(self, input, out);
    }

    //
    // Finishes the operation, writing the tail into out and returning the
    // count of bytes written, at most 16. For ECB and CBC encryption with
    // padding the tail is the padded final block; for decryption with
    // padding it is the held-back block with its padding stripped, and bad
    // padding returns InvalidPadding. For the authenticated modes final
    // checks or records the tag and writes no bytes, returning
    // AuthenticationFailed when a decryption tag does not match. The
    // capacity of out is at least 32 bytes.
    //
    pub fn final(self: *Cipher, out: []u8) CipherError!usize {
        assert(!self.finished);
        assert(out.len >= 32);
        return cipher_final(self, out);
    }
};

//
// Creates a cipher operation in either direction, checking the key and
// initial vector lengths against the mode and preparing the mode state:
// chaining value, counter, GHASH or Poly1305 state. Cipher.init_encrypt and
// Cipher.init_decrypt are the entry points callers use.
//
pub fn cipher_init(
    mode: CipherMode,
    key: []const u8,
    iv: []const u8,
    gpa: Allocator,
    encrypting: bool,
) CipherError!Cipher {
    assert(key.len <= 64);
    assert(iv.len <= 4096);
    if (cipher_mode_is_aes(mode)) {
        if (aes_key_bits_from_length(@intCast(key.len)) == null) {
            return error.InvalidKeyLength;
        }
    } else {
        if (key.len != 32) {
            return error.InvalidKeyLength;
        }
    }
    const iv_is_valid: bool = switch (mode) {
        .ecb => iv.len == 0,
        .cbc, .ctr, .cfb, .cfb8, .cfb1, .ofb => iv.len == 16,
        .gcm => iv.len >= 1 and iv.len <= 1024,
        .ccm => iv.len >= 7 and iv.len <= 13,
        .chacha20_poly1305 => iv.len == 12,
        .chacha20 => iv.len == 16,
    };
    if (!iv_is_valid) {
        return error.InvalidIvLength;
    }
    var cipher = Cipher{
        .mode = mode,
        .encrypting = encrypting,
        .key = [_]u8{0} ** 32,
        .key_length = @intCast(key.len),
        .iv_bytes = [_]u8{0} ** 16,
        .iv_length = @intCast(iv.len),
        .auto_padding = true,
        .tag_length = 16,
        .tag = [_]u8{0} ** 16,
        .aad_length = 0,
        .data_length = 0,
        .aad_closed = false,
        .finished = false,
        .deinitialized = false,
        .allocation_failed = false,
        .plaintext_length = null,
        .chain = [_]u8{0} ** 16,
        .feedback = [_]u8{0} ** 16,
        .keystream = [_]u8{0} ** 64,
        .keystream_offset = 0,
        .keystream_length = 0,
        .partial = [_]u8{0} ** 16,
        .partial_length = 0,
        .ghash_state = null,
        .poly1305_state = null,
        .gcm_initial_counter = [_]u8{0} ** 16,
        .chacha_counter = 0,
        .chacha_nonce = [_]u8{0} ** 12,
        .gpa = gpa,
        .aad_buffer = ByteBuffer.init(),
        .message_buffer = ByteBuffer.init(),
    };
    @memcpy(cipher.key[0..key.len], key);
    if (iv.len <= 16) {
        @memcpy(cipher.iv_bytes[0..iv.len], iv);
    }
    switch (mode) {
        .ecb => {},
        .cbc, .ctr, .cfb, .cfb8, .cfb1, .ofb => {
            @memcpy(&cipher.chain, iv[0..16]);
        },
        .gcm => cipher_init_gcm(&cipher, iv),
        .ccm => cipher_format_ccm_counter(&cipher, 1),
        .chacha20_poly1305 => cipher_init_chacha20_poly1305(&cipher, iv),
        .chacha20 => {
            cipher.chacha_counter = std.mem.readInt(u32, iv[0..4], .little);
            @memcpy(&cipher.chacha_nonce, iv[4..16]);
        },
    }
    assert(cipher.key_length == key.len);
    assert(cipher.iv_length == iv.len);
    return cipher;
}

//
// Prepares an AES-GCM operation: derives the GHASH key from the encryption
// of the zero block, computes the initial counter block from the initial
// vector of whatever length the caller gave, and sets the counter to the
// block after it, where data encryption starts. cipher_init calls it.
//
pub fn cipher_init_gcm(cipher: *Cipher, iv: []const u8) void {
    assert(cipher.mode == .gcm);
    assert(iv.len >= 1);
    assert(iv.len <= 1024);
    const bits = aes_key_bits_from_length(cipher.key_length).?;
    const zero_block = [_]u8{0} ** 16;
    var hash_key: [16]u8 = undefined;
    aes_encrypt_block(bits, cipher.key[0..cipher.key_length], &zero_block, &hash_key);
    cipher.ghash_state = Ghash.init(&hash_key);
    if (iv.len == 12) {
        @memcpy(cipher.gcm_initial_counter[0..12], iv);
        std.mem.writeInt(u32, cipher.gcm_initial_counter[12..16], 1, .big);
    } else {
        var iv_hash = Ghash.init(&hash_key);
        iv_hash.update(iv);
        iv_hash.pad();
        var length_block = [_]u8{0} ** 16;
        std.mem.writeInt(u64, length_block[8..16], iv.len * 8, .big);
        iv_hash.update(&length_block);
        iv_hash.final(&cipher.gcm_initial_counter);
    }
    cipher.chain = cipher.gcm_initial_counter;
    cipher_increment_counter_32(&cipher.chain);
    std.crypto.secureZero(u8, &hash_key);
    assert(cipher.ghash_state != null);
    assert(cipher.keystream_length == 0);
}

//
// Prepares a ChaCha20-Poly1305 operation: keys Poly1305 from the first 32
// bytes of the ChaCha20 block at counter zero and sets the data counter to
// one, as RFC 8439 defines the construction. cipher_init calls it.
//
pub fn cipher_init_chacha20_poly1305(cipher: *Cipher, iv: []const u8) void {
    assert(cipher.mode == .chacha20_poly1305);
    assert(iv.len == 12);
    assert(cipher.key_length == 32);
    @memcpy(&cipher.chacha_nonce, iv[0..12]);
    var first_block: [64]u8 = undefined;
    ChaCha20IETF.stream(&first_block, 0, cipher.key, cipher.chacha_nonce);
    cipher.poly1305_state = Poly1305.init(first_block[0..32]);
    std.crypto.secureZero(u8, &first_block);
    cipher.chacha_counter = 1;
    assert(cipher.poly1305_state != null);
    assert(cipher.chacha_counter == 1);
}

//
// Writes the AES-CCM counter block for a counter value into the chaining
// value: a flags byte holding the counter field width minus one, the nonce,
// and the counter big-endian in the remaining bytes. cipher_init formats
// counter one, where data encryption starts, and final formats counter zero,
// whose encryption masks the tag.
//
pub fn cipher_format_ccm_counter(cipher: *Cipher, counter: u64) void {
    assert(cipher.mode == .ccm);
    assert(cipher.iv_length >= 7);
    assert(cipher.iv_length <= 13);
    const counter_width: u32 = 15 - cipher.iv_length;
    cipher.chain = [_]u8{0} ** 16;
    cipher.chain[0] = @intCast(counter_width - 1);
    @memcpy(cipher.chain[1..][0..cipher.iv_length], cipher.iv_bytes[0..cipher.iv_length]);
    var remaining = counter;
    var index: u32 = 16;
    while (index > 16 - counter_width) {
        index -= 1;
        cipher.chain[index] = @intCast(remaining & 0xff);
        remaining >>= 8;
    }
    assert(remaining == 0);
    assert(cipher.chain[0] == counter_width - 1);
}

//
// Increments the last 32 bits of a counter block big-endian, leaving the
// first 96 bits fixed, which is the counter rule AES-GCM defines. The AES-CTR
// mode and AES-CCM use their own widths and do not call this.
//
pub fn cipher_increment_counter_32(counter_block: *[16]u8) void {
    assert(counter_block.len == 16);
    assert(@sizeOf(u32) == 4);
    const value = std.mem.readInt(u32, counter_block[12..16], .big);
    std.mem.writeInt(u32, counter_block[12..16], value +% 1, .big);
    assert(counter_block.len == 16);
}

//
// Increments a whole 16-byte counter block big-endian, which is the counter
// rule OpenSSL applies to AES-CTR, carrying from the last byte through the
// whole block.
//
pub fn cipher_increment_counter_128(counter_block: *[16]u8) void {
    assert(counter_block.len == 16);
    assert(@sizeOf(u8) == 1);
    var index: usize = 16;
    while (index > 0) {
        index -= 1;
        counter_block[index] +%= 1;
        if (counter_block[index] != 0) {
            break;
        }
    }
    assert(counter_block.len == 16);
}

//
// Transforms one chunk of input for a Cipher operation and returns the count
// of bytes written to out. Cipher.update is the entry point; this function
// closes the associated data, counts the message bytes and dispatches to the
// mode implementation.
//
pub fn cipher_update(cipher: *Cipher, input: []const u8, out: []u8) usize {
    assert(!cipher.finished);
    assert(out.len >= input.len + 32 or input.len == 0);
    cipher_close_aad(cipher);
    cipher.data_length += input.len;
    const written: usize = switch (cipher.mode) {
        .ecb, .cbc => cipher_update_block_mode(cipher, input, out),
        .ctr, .cfb, .ofb, .gcm, .ccm => cipher_update_aes_stream(cipher, input, out),
        .cfb8 => cipher_update_cfb8(cipher, input, out),
        .cfb1 => cipher_update_cfb1(cipher, input, out),
        .chacha20_poly1305, .chacha20 => cipher_update_chacha(cipher, input, out),
    };
    assert(written <= input.len + 16);
    assert(cipher.data_length >= input.len);
    return written;
}

//
// Closes the associated data of an authenticated operation, padding the
// GHASH or Poly1305 state to a block boundary so message bytes start a fresh
// block, as both constructions require. The first update or final call runs
// it; later calls change no state.
//
pub fn cipher_close_aad(cipher: *Cipher) void {
    assert(cipher.key_length <= 32);
    assert(!cipher.finished or cipher.aad_closed);
    if (cipher.aad_closed) {
        return;
    }
    cipher.aad_closed = true;
    switch (cipher.mode) {
        .gcm => cipher.ghash_state.?.pad(),
        .chacha20_poly1305 => cipher.poly1305_state.?.pad(),
        else => {},
    }
    assert(cipher.aad_closed);
}

//
// Transforms input in ECB or CBC, buffering a partial block between calls
// and, for decryption with padding, holding the last complete block back so
// final can strip its padding. Returns the count of bytes written, which can
// be less than the input length while bytes accumulate.
//
pub fn cipher_update_block_mode(cipher: *Cipher, input: []const u8, out: []u8) usize {
    assert(cipher.mode == .ecb or cipher.mode == .cbc);
    assert(cipher.partial_length <= 16);
    const hold_back = !cipher.encrypting and cipher.auto_padding;
    var consumed: usize = 0;
    var written: usize = 0;
    if (cipher.partial_length > 0) {
        const wanted = @min(16 - cipher.partial_length, input.len);
        @memcpy(
            cipher.partial[cipher.partial_length..][0..wanted],
            input[0..wanted],
        );
        cipher.partial_length += @intCast(wanted);
        consumed += wanted;
        if (cipher.partial_length == 16) {
            if (!hold_back or consumed < input.len) {
                cipher_process_block(
                    cipher,
                    &cipher.partial,
                    out[written..][0..16],
                );
                written += 16;
                cipher.partial_length = 0;
            }
        }
    }
    while (input.len - consumed >= 16) {
        if (hold_back and input.len - consumed == 16) {
            break;
        }
        cipher_process_block(
            cipher,
            input[consumed..][0..16],
            out[written..][0..16],
        );
        consumed += 16;
        written += 16;
    }
    if (consumed < input.len) {
        const tail = input[consumed..];
        assert(tail.len <= 16);
        assert(cipher.partial_length == 0);
        @memcpy(cipher.partial[0..tail.len], tail);
        cipher.partial_length = @intCast(tail.len);
    }
    assert(written <= input.len + 16);
    assert(cipher.partial_length <= 16);
    return written;
}

//
// Transforms one complete block in ECB or CBC, applying the chaining value
// CBC requires and recording the ciphertext block as the next chaining
// value. The input and output blocks may be the same memory.
//
pub fn cipher_process_block(
    cipher: *Cipher,
    input: *const [16]u8,
    out: *[16]u8,
) void {
    assert(cipher.mode == .ecb or cipher.mode == .cbc);
    assert(cipher_mode_is_aes(cipher.mode));
    const bits = aes_key_bits_from_length(cipher.key_length).?;
    const key = cipher.key[0..cipher.key_length];
    const block = input.*;
    if (cipher.encrypting) {
        var prepared = block;
        if (cipher.mode == .cbc) {
            for (&prepared, cipher.chain) |*byte, chain_byte| {
                byte.* ^= chain_byte;
            }
        }
        aes_encrypt_block(bits, key, &prepared, out);
        if (cipher.mode == .cbc) {
            cipher.chain = out.*;
        }
    } else {
        var recovered: [16]u8 = undefined;
        aes_decrypt_block(bits, key, &block, &recovered);
        if (cipher.mode == .cbc) {
            for (&recovered, cipher.chain) |*byte, chain_byte| {
                byte.* ^= chain_byte;
            }
            cipher.chain = block;
        }
        out.* = recovered;
    }
    assert(out.len == 16);
}

//
// Transforms input in an AES stream mode, CTR, CFB, OFB, GCM or CCM, by
// exclusive-oring it with keystream blocks cipher_next_keystream_block
// generates. GCM feeds the ciphertext to GHASH and CCM buffers the plaintext
// for its final authentication code, each on the correct side of the
// exclusive-or so in-place operation works. Returns the input length.
//
pub fn cipher_update_aes_stream(cipher: *Cipher, input: []const u8, out: []u8) usize {
    assert(cipher_mode_is_aes(cipher.mode));
    assert(cipher.keystream_offset <= cipher.keystream_length);
    var written: usize = 0;
    while (written < input.len) {
        if (cipher.keystream_offset >= cipher.keystream_length) {
            cipher_next_keystream_block(cipher);
        }
        const segment = @min(
            cipher.keystream_length - cipher.keystream_offset,
            input.len - written,
        );
        const input_segment = input[written..][0..segment];
        const out_segment = out[written..][0..segment];
        if (cipher.mode == .gcm and !cipher.encrypting) {
            cipher.ghash_state.?.update(input_segment);
        }
        if (cipher.mode == .ccm and cipher.encrypting) {
            cipher.message_buffer.append(cipher.gpa, input_segment) catch {
                cipher.allocation_failed = true;
            };
        }
        for (input_segment, out_segment, 0..) |input_byte, *out_byte, index| {
            const keystream_index = cipher.keystream_offset + index;
            out_byte.* = input_byte ^ cipher.keystream[keystream_index];
            if (cipher.mode == .cfb) {
                if (cipher.encrypting) {
                    cipher.feedback[keystream_index] = out_byte.*;
                } else {
                    cipher.feedback[keystream_index] = input_byte;
                }
            }
        }
        if (cipher.mode == .gcm and cipher.encrypting) {
            cipher.ghash_state.?.update(out_segment);
        }
        if (cipher.mode == .ccm and !cipher.encrypting) {
            cipher.message_buffer.append(cipher.gpa, out_segment) catch {
                cipher.allocation_failed = true;
            };
        }
        cipher.keystream_offset += @intCast(segment);
        written += segment;
        if (cipher.mode == .cfb and cipher.keystream_offset == 16) {
            cipher.chain = cipher.feedback;
        }
    }
    assert(written == input.len);
    assert(cipher.keystream_offset <= 16);
    return written;
}

//
// Generates the next 16-byte keystream block of an AES stream mode from the
// chaining value and advances the chaining value by the mode's rule: the
// whole counter for CTR, the last 32 bits for GCM, the counter field for
// CCM, the encrypted block itself for OFB, and nothing for CFB, whose next
// chaining value is the ciphertext segment the caller collects.
//
pub fn cipher_next_keystream_block(cipher: *Cipher) void {
    assert(cipher_mode_is_aes(cipher.mode));
    assert(cipher.keystream_offset >= cipher.keystream_length);
    const bits = aes_key_bits_from_length(cipher.key_length).?;
    const key = cipher.key[0..cipher.key_length];
    const chaining_value = cipher.chain;
    aes_encrypt_block(bits, key, &chaining_value, cipher.keystream[0..16]);
    switch (cipher.mode) {
        .ctr => cipher_increment_counter_128(&cipher.chain),
        .gcm => cipher_increment_counter_32(&cipher.chain),
        .ccm => cipher_increment_ccm_counter(cipher),
        .ofb => cipher.chain = cipher.keystream[0..16].*,
        .cfb => cipher.feedback = [_]u8{0} ** 16,
        else => unreachable,
    }
    cipher.keystream_offset = 0;
    cipher.keystream_length = 16;
    assert(cipher.keystream_length == 16);
}

//
// Increments the AES-CCM counter field, the last bytes of the counter block
// after the flags byte and nonce, big-endian. The field width is 15 minus
// the nonce length, fixed at init.
//
pub fn cipher_increment_ccm_counter(cipher: *Cipher) void {
    assert(cipher.mode == .ccm);
    assert(cipher.iv_length >= 7);
    assert(cipher.iv_length <= 13);
    var index: usize = 16;
    while (index > 16 - (15 - cipher.iv_length)) {
        index -= 1;
        cipher.chain[index] +%= 1;
        if (cipher.chain[index] != 0) {
            break;
        }
    }
    assert(cipher.chain[0] == 14 - cipher.iv_length);
}

//
// Transforms input in CFB8, where each byte exclusive-ors with the first
// byte of the encryption of the shift register and the ciphertext byte then
// shifts into the register. Returns the input length.
//
pub fn cipher_update_cfb8(cipher: *Cipher, input: []const u8, out: []u8) usize {
    assert(cipher.mode == .cfb8);
    assert(cipher.key_length >= 16);
    const bits = aes_key_bits_from_length(cipher.key_length).?;
    const key = cipher.key[0..cipher.key_length];
    for (input, out[0..input.len]) |input_byte, *out_byte| {
        var encrypted: [16]u8 = undefined;
        const shift_register = cipher.chain;
        aes_encrypt_block(bits, key, &shift_register, &encrypted);
        out_byte.* = input_byte ^ encrypted[0];
        var feedback_byte = input_byte;
        if (cipher.encrypting) {
            feedback_byte = out_byte.*;
        }
        std.mem.copyForwards(u8, cipher.chain[0..15], cipher.chain[1..16]);
        cipher.chain[15] = feedback_byte;
    }
    assert(cipher.chain.len == 16);
    return input.len;
}

//
// Transforms input in CFB1, where each bit exclusive-ors with the top bit of
// the encryption of the shift register and the ciphertext bit then shifts
// into the register, most significant bit first. Returns the input length.
//
pub fn cipher_update_cfb1(cipher: *Cipher, input: []const u8, out: []u8) usize {
    assert(cipher.mode == .cfb1);
    assert(cipher.key_length >= 16);
    const bits = aes_key_bits_from_length(cipher.key_length).?;
    const key = cipher.key[0..cipher.key_length];
    for (input, out[0..input.len]) |input_byte, *out_byte| {
        var assembled: u8 = 0;
        for (0..8) |bit_index| {
            const shift: u3 = @intCast(7 - bit_index);
            const input_bit = (input_byte >> shift) & 1;
            var encrypted: [16]u8 = undefined;
            const shift_register = cipher.chain;
            aes_encrypt_block(bits, key, &shift_register, &encrypted);
            const output_bit = input_bit ^ (encrypted[0] >> 7);
            assembled |= output_bit << shift;
            var feedback_bit = input_bit;
            if (cipher.encrypting) {
                feedback_bit = output_bit;
            }
            for (0..15) |byte_index| {
                cipher.chain[byte_index] =
                    (cipher.chain[byte_index] << 1) | (cipher.chain[byte_index + 1] >> 7);
            }
            cipher.chain[15] = (cipher.chain[15] << 1) | feedback_bit;
        }
        out_byte.* = assembled;
    }
    assert(cipher.chain.len == 16);
    return input.len;
}

//
// Transforms input in a ChaCha20 form by exclusive-oring it with 64-byte
// keystream blocks. ChaCha20-Poly1305 feeds the ciphertext to Poly1305 on
// the correct side of the exclusive-or so in-place operation works. Returns
// the input length.
//
pub fn cipher_update_chacha(cipher: *Cipher, input: []const u8, out: []u8) usize {
    assert(cipher.mode == .chacha20 or cipher.mode == .chacha20_poly1305);
    assert(cipher.key_length == 32);
    var written: usize = 0;
    while (written < input.len) {
        if (cipher.keystream_offset >= cipher.keystream_length) {
            ChaCha20IETF.stream(
                &cipher.keystream,
                cipher.chacha_counter,
                cipher.key,
                cipher.chacha_nonce,
            );
            cipher.chacha_counter +%= 1;
            cipher.keystream_offset = 0;
            cipher.keystream_length = 64;
        }
        const segment = @min(
            cipher.keystream_length - cipher.keystream_offset,
            input.len - written,
        );
        const input_segment = input[written..][0..segment];
        const out_segment = out[written..][0..segment];
        if (cipher.mode == .chacha20_poly1305 and !cipher.encrypting) {
            cipher.poly1305_state.?.update(input_segment);
        }
        for (input_segment, out_segment, 0..) |input_byte, *out_byte, index| {
            out_byte.* = input_byte ^
                cipher.keystream[cipher.keystream_offset + index];
        }
        if (cipher.mode == .chacha20_poly1305 and cipher.encrypting) {
            cipher.poly1305_state.?.update(out_segment);
        }
        cipher.keystream_offset += @intCast(segment);
        written += segment;
    }
    assert(written == input.len);
    assert(cipher.keystream_offset <= 64);
    return written;
}

//
// Finishes a Cipher operation and returns the count of tail bytes written to
// out. Cipher.final is the entry point; this function marks the operation
// spent, reports a recorded AES-CCM allocation failure, and dispatches to
// the mode completion, which checks padding or the authentication tag.
//
pub fn cipher_final(cipher: *Cipher, out: []u8) CipherError!usize {
    assert(!cipher.finished);
    assert(out.len >= 32);
    cipher_close_aad(cipher);
    cipher.finished = true;
    if (cipher.allocation_failed) {
        return error.OutOfMemory;
    }
    const written: usize = switch (cipher.mode) {
        .ecb, .cbc => try cipher_final_block_mode(cipher, out),
        .ctr, .cfb, .cfb8, .cfb1, .ofb, .chacha20 => 0,
        .gcm => try cipher_final_gcm(cipher),
        .ccm => try cipher_final_ccm(cipher),
        .chacha20_poly1305 => try cipher_final_chacha20_poly1305(cipher),
    };
    assert(written <= 16);
    assert(cipher.finished);
    return written;
}

//
// Finishes an ECB or CBC operation: emits the padded final block when
// encrypting with padding, strips and checks the padding of the held-back
// block when decrypting with padding, and rejects a trailing partial block
// when padding is off, as Node.js rejects data that is not a multiple of the
// block length in that case.
//
pub fn cipher_final_block_mode(cipher: *Cipher, out: []u8) CipherError!usize {
    assert(cipher.mode == .ecb or cipher.mode == .cbc);
    assert(out.len >= 32);
    if (cipher.encrypting) {
        if (!cipher.auto_padding) {
            if (cipher.partial_length != 0) {
                return error.InvalidLength;
            }
            return 0;
        }
        assert(cipher.partial_length < 16);
        const padding_length: u8 = @intCast(16 - cipher.partial_length);
        for (cipher.partial[cipher.partial_length..]) |*byte| {
            byte.* = padding_length;
        }
        cipher_process_block(cipher, &cipher.partial, out[0..16]);
        cipher.partial_length = 0;
        return 16;
    }
    if (!cipher.auto_padding) {
        if (cipher.partial_length != 0) {
            return error.InvalidLength;
        }
        return 0;
    }
    if (cipher.partial_length != 16) {
        return error.InvalidLength;
    }
    var recovered: [16]u8 = undefined;
    cipher_process_block(cipher, &cipher.partial, &recovered);
    cipher.partial_length = 0;
    const padding_length = recovered[15];
    if (padding_length < 1 or padding_length > 16) {
        return error.InvalidPadding;
    }
    var mismatch: u8 = 0;
    for (recovered, 0..) |byte, index| {
        if (index >= 16 - padding_length) {
            mismatch |= byte ^ padding_length;
        }
    }
    if (mismatch != 0) {
        return error.InvalidPadding;
    }
    const written = 16 - padding_length;
    @memcpy(out[0..written], recovered[0..written]);
    assert(written < 16);
    return written;
}

//
// Finishes an AES-GCM operation: completes GHASH over the ciphertext and the
// length block, masks the result with the encryption of the initial counter
// block to form the tag, then records the tag when encrypting or compares
// the recorded tag against it when decrypting. Writes no bytes.
//
pub fn cipher_final_gcm(cipher: *Cipher) CipherError!usize {
    assert(cipher.mode == .gcm);
    assert(cipher.ghash_state != null);
    if (!cipher_tag_length_is_valid(.gcm, cipher.tag_length)) {
        return error.InvalidTagLength;
    }
    var ghash_state = &cipher.ghash_state.?;
    ghash_state.pad();
    var length_block = [_]u8{0} ** 16;
    std.mem.writeInt(u64, length_block[0..8], cipher.aad_length * 8, .big);
    std.mem.writeInt(u64, length_block[8..16], cipher.data_length * 8, .big);
    ghash_state.update(&length_block);
    var hash_result: [16]u8 = undefined;
    ghash_state.final(&hash_result);
    const bits = aes_key_bits_from_length(cipher.key_length).?;
    var mask: [16]u8 = undefined;
    aes_encrypt_block(
        bits,
        cipher.key[0..cipher.key_length],
        &cipher.gcm_initial_counter,
        &mask,
    );
    var computed_tag: [16]u8 = undefined;
    for (&computed_tag, hash_result, mask) |*byte, hash_byte, mask_byte| {
        byte.* = hash_byte ^ mask_byte;
    }
    try cipher_check_or_record_tag(cipher, &computed_tag);
    assert(cipher.tag_length <= 16);
    return 0;
}

//
// Finishes a ChaCha20-Poly1305 operation: completes Poly1305 over the
// ciphertext and the length block, then records the tag when encrypting or
// compares the recorded tag against it when decrypting. Writes no bytes.
//
pub fn cipher_final_chacha20_poly1305(cipher: *Cipher) CipherError!usize {
    assert(cipher.mode == .chacha20_poly1305);
    assert(cipher.poly1305_state != null);
    if (!cipher_tag_length_is_valid(.chacha20_poly1305, cipher.tag_length)) {
        return error.InvalidTagLength;
    }
    var poly1305_state = &cipher.poly1305_state.?;
    poly1305_state.pad();
    var length_block = [_]u8{0} ** 16;
    std.mem.writeInt(u64, length_block[0..8], cipher.aad_length, .little);
    std.mem.writeInt(u64, length_block[8..16], cipher.data_length, .little);
    poly1305_state.update(&length_block);
    var computed_tag: [16]u8 = undefined;
    poly1305_state.final(&computed_tag);
    try cipher_check_or_record_tag(cipher, &computed_tag);
    assert(cipher.tag_length <= 16);
    return 0;
}

//
// Records a computed authentication tag when encrypting, or compares the tag
// set_auth_tag recorded against the computed tag when decrypting, over the
// tag length in force and in constant time. The authenticated mode
// completions call it with the full 16-byte tag they computed.
//
pub fn cipher_check_or_record_tag(
    cipher: *Cipher,
    computed_tag: *const [16]u8,
) CipherError!void {
    assert(cipher_mode_is_aead(cipher.mode));
    assert(cipher.tag_length >= 4);
    assert(cipher.tag_length <= 16);
    if (cipher.encrypting) {
        cipher.tag = computed_tag.*;
        return;
    }
    const matches = timing_safe_equal(
        cipher.tag[0..cipher.tag_length],
        computed_tag[0..cipher.tag_length],
    );
    if (!matches) {
        return error.AuthenticationFailed;
    }
    assert(matches);
}

//
// Finishes an AES-CCM operation: checks the declared message length when one
// was set, computes the CBC-MAC over the buffered associated data and
// message, masks it with the encryption of the counter-zero block to form
// the tag, then records or compares the tag. Writes no bytes.
//
pub fn cipher_final_ccm(cipher: *Cipher) CipherError!usize {
    assert(cipher.mode == .ccm);
    assert(cipher.message_buffer.length == cipher.data_length);
    assert(cipher.aad_buffer.length == cipher.aad_length);
    if (!cipher_tag_length_is_valid(.ccm, cipher.tag_length)) {
        return error.InvalidTagLength;
    }
    if (cipher.plaintext_length) |declared_length| {
        if (declared_length != cipher.data_length) {
            return error.InvalidLength;
        }
    }
    var mac: [16]u8 = undefined;
    cipher_ccm_mac(cipher, &mac);
    cipher_format_ccm_counter(cipher, 0);
    const bits = aes_key_bits_from_length(cipher.key_length).?;
    var mask: [16]u8 = undefined;
    aes_encrypt_block(bits, cipher.key[0..cipher.key_length], &cipher.chain, &mask);
    var computed_tag: [16]u8 = undefined;
    for (&computed_tag, mac, mask) |*byte, mac_byte, mask_byte| {
        byte.* = mac_byte ^ mask_byte;
    }
    try cipher_check_or_record_tag(cipher, &computed_tag);
    assert(cipher.tag_length <= 16);
    return 0;
}

//
// Computes the AES-CCM CBC-MAC over the first block, the length-encoded
// associated data and the buffered message, writing the 16-byte result into
// out. cipher_final_ccm masks the result to form the tag.
//
pub fn cipher_ccm_mac(cipher: *Cipher, out: *[16]u8) void {
    assert(cipher.mode == .ccm);
    assert(cipher_tag_length_is_valid(.ccm, cipher.tag_length));
    const counter_width: u32 = 15 - cipher.iv_length;
    var first_block = [_]u8{0} ** 16;
    var flags: u8 = @intCast(counter_width - 1);
    flags |= @intCast(((cipher.tag_length - 2) / 2) << 3);
    if (cipher.aad_length > 0) {
        flags |= 0x40;
    }
    first_block[0] = flags;
    @memcpy(
        first_block[1..][0..cipher.iv_length],
        cipher.iv_bytes[0..cipher.iv_length],
    );
    var remaining_length = cipher.data_length;
    var index: u32 = 16;
    while (index > 16 - counter_width) {
        index -= 1;
        first_block[index] = @intCast(remaining_length & 0xff);
        remaining_length >>= 8;
    }
    assert(remaining_length == 0);
    const bits = aes_key_bits_from_length(cipher.key_length).?;
    const key = cipher.key[0..cipher.key_length];
    aes_encrypt_block(bits, key, &first_block, out);
    var pending = [_]u8{0} ** 16;
    var pending_length: u32 = 0;
    if (cipher.aad_length > 0) {
        var length_encoding: [10]u8 = undefined;
        const encoding_length = cipher_ccm_aad_length_encoding(
            cipher.aad_length,
            &length_encoding,
        );
        cipher_ccm_mac_feed(
            cipher,
            out,
            &pending,
            &pending_length,
            length_encoding[0..encoding_length],
        );
        cipher_ccm_mac_feed(
            cipher,
            out,
            &pending,
            &pending_length,
            cipher.aad_buffer.bytes(),
        );
        cipher_ccm_mac_flush(cipher, out, &pending, &pending_length);
    }
    cipher_ccm_mac_feed(
        cipher,
        out,
        &pending,
        &pending_length,
        cipher.message_buffer.bytes(),
    );
    cipher_ccm_mac_flush(cipher, out, &pending, &pending_length);
    assert(pending_length == 0);
    assert(bits == aes_key_bits_from_length(cipher.key_length).?);
}

//
// Writes the AES-CCM associated data length encoding into out and returns
// its length: two bytes big-endian below 65280, a 0xff 0xfe marker and four
// bytes up to the 32-bit limit, or a 0xff 0xff marker and eight bytes above
// it, as RFC 3610 defines.
//
pub fn cipher_ccm_aad_length_encoding(length: u64, out: *[10]u8) u32 {
    assert(length > 0);
    assert(out.len == 10);
    if (length < 65280) {
        std.mem.writeInt(u16, out[0..2], @intCast(length), .big);
        return 2;
    }
    if (length <= 0xffffffff) {
        out[0] = 0xff;
        out[1] = 0xfe;
        std.mem.writeInt(u32, out[2..6], @intCast(length), .big);
        return 6;
    }
    out[0] = 0xff;
    out[1] = 0xff;
    std.mem.writeInt(u64, out[2..10], length, .big);
    return 10;
}

//
// Feeds bytes into the AES-CCM CBC-MAC, combining each completed 16-byte
// block with the running MAC value and encrypting it. A trailing partial
// block stays in pending for the next feed or for cipher_ccm_mac_flush.
//
pub fn cipher_ccm_mac_feed(
    cipher: *Cipher,
    mac: *[16]u8,
    pending: *[16]u8,
    pending_length: *u32,
    bytes: []const u8,
) void {
    assert(cipher.mode == .ccm);
    assert(pending_length.* < 16);
    const bits = aes_key_bits_from_length(cipher.key_length).?;
    const key = cipher.key[0..cipher.key_length];
    var remaining = bytes;
    if (pending_length.* > 0) {
        const wanted = @min(16 - pending_length.*, remaining.len);
        @memcpy(pending[pending_length.*..][0..wanted], remaining[0..wanted]);
        pending_length.* += @intCast(wanted);
        remaining = remaining[wanted..];
        if (pending_length.* == 16) {
            cipher_ccm_mac_block(bits, key, mac, pending);
            pending_length.* = 0;
        }
    }
    while (remaining.len >= 16) {
        cipher_ccm_mac_block(bits, key, mac, remaining[0..16]);
        remaining = remaining[16..];
    }
    if (remaining.len > 0) {
        @memcpy(pending[0..remaining.len], remaining);
        pending_length.* = @intCast(remaining.len);
    }
    assert(pending_length.* < 16);
}

//
// Pads a trailing partial AES-CCM MAC block with zero bytes and combines it
// into the running MAC value, ending a section of the MAC input. A section
// that ended on a block boundary adds no block.
//
pub fn cipher_ccm_mac_flush(
    cipher: *Cipher,
    mac: *[16]u8,
    pending: *[16]u8,
    pending_length: *u32,
) void {
    assert(cipher.mode == .ccm);
    assert(pending_length.* < 16);
    if (pending_length.* == 0) {
        return;
    }
    for (pending[pending_length.*..]) |*byte| {
        byte.* = 0;
    }
    const bits = aes_key_bits_from_length(cipher.key_length).?;
    cipher_ccm_mac_block(bits, cipher.key[0..cipher.key_length], mac, pending);
    pending_length.* = 0;
    assert(pending_length.* == 0);
}

//
// Combines one 16-byte block into the AES-CCM CBC-MAC value by exclusive-or
// and AES encryption, the step every MAC block takes.
//
pub fn cipher_ccm_mac_block(
    bits: AesKeyBits,
    key: []const u8,
    mac: *[16]u8,
    block: *const [16]u8,
) void {
    assert(key.len == aes_key_length(bits));
    assert(block.len == 16);
    var combined: [16]u8 = undefined;
    for (&combined, mac.*, block.*) |*byte, mac_byte, block_byte| {
        byte.* = mac_byte ^ block_byte;
    }
    aes_encrypt_block(bits, key, &combined, mac);
    assert(mac.len == 16);
}

//
// Returns whether two byte strings are equal, comparing every byte in
// constant time when the lengths match so the result leaks no position of
// the first difference through timing. Strings of different lengths return
// false at once, as Node.js timingSafeEqual requires equal lengths and the
// node:crypto layer checks them before calling.
//
pub fn timing_safe_equal(first: []const u8, second: []const u8) bool {
    assert(first.len <= 1024 * 1024 * 1024);
    assert(second.len <= 1024 * 1024 * 1024);
    if (first.len != second.len) {
        return false;
    }
    var difference: u8 = 0;
    for (first, second) |first_byte, second_byte| {
        difference |= first_byte ^ second_byte;
    }
    std.crypto.timing_safe.classify(&difference);
    const equal = difference == 0;
    std.crypto.timing_safe.declassify(&difference);
    assert(equal or difference != 0);
    return equal;
}

//
// Returns an integer drawn uniformly from zero up to but not including
// range, which is at least one, using random bytes from fill. Each attempt
// draws eight bytes, masks them to the smallest power-of-two range that
// covers range, and rejects a masked value at or above range, so every
// result is equally likely and no modulo bias enters. A range of one returns
// zero without drawing. The attempt limit turns a fill function that never
// produces an acceptable value, which a working random source does with
// probability below one half per attempt, into a crash rather than a loop
// that never ends.
//
pub fn random_int_below(range: u64, fill: *const fn ([]u8) void) u64 {
    assert(range >= 1);
    assert(@sizeOf(u64) == 8);
    if (range == 1) {
        return 0;
    }
    const mask_bits: u6 = @intCast(64 - @clz(range - 1));
    var mask: u64 = std.math.maxInt(u64);
    if (mask_bits < 64) {
        mask = (@as(u64, 1) << mask_bits) - 1;
    }
    assert(mask >= range - 1);
    for (0..1024) |_| {
        var drawn_bytes: [8]u8 = undefined;
        fill(&drawn_bytes);
        const candidate = std.mem.readInt(u64, &drawn_bytes, .little) & mask;
        if (candidate < range) {
            assert(candidate < range);
            return candidate;
        }
    }
    unreachable;
}

//
// Writes a version 4 UUID in the canonical lower-case hyphenated form into
// out, taking the randomness from bytes and setting the version and variant
// bits on a copy, so the caller's bytes keep their values. The node:crypto
// layer fills bytes from the platform random source for randomUUID.
//
pub fn format_uuid(bytes: *const [16]u8, out: *[36]u8) void {
    assert(bytes.len == 16);
    assert(out.len == 36);
    var adjusted = bytes.*;
    adjusted[6] = (adjusted[6] & 0x0f) | 0x40;
    adjusted[8] = (adjusted[8] & 0x3f) | 0x80;
    format_uuid_bytes(&adjusted, out);
    assert(out[14] == '4');
    assert(out[19] == '8' or out[19] == '9' or out[19] == 'a' or out[19] == 'b');
}

//
// Writes a version 7 UUID in the canonical lower-case hyphenated form into
// out: the 48-bit millisecond timestamp big-endian in the first six bytes,
// the version and variant bits set, and the remaining bits from bytes. The
// timestamp fits in 48 bits, which every current epoch millisecond value
// does by a wide margin.
//
pub fn format_uuid_v7(timestamp_ms: u64, bytes: *const [16]u8, out: *[36]u8) void {
    assert(timestamp_ms < (@as(u64, 1) << 48));
    assert(bytes.len == 16);
    assert(out.len == 36);
    var adjusted = bytes.*;
    var remaining = timestamp_ms;
    var index: usize = 6;
    while (index > 0) {
        index -= 1;
        adjusted[index] = @intCast(remaining & 0xff);
        remaining >>= 8;
    }
    assert(remaining == 0);
    adjusted[6] = (adjusted[6] & 0x0f) | 0x70;
    adjusted[8] = (adjusted[8] & 0x3f) | 0x80;
    format_uuid_bytes(&adjusted, out);
    assert(out[14] == '7');
    assert(out[19] == '8' or out[19] == '9' or out[19] == 'a' or out[19] == 'b');
}

//
// Writes sixteen bytes as a canonical lower-case hyphenated UUID string into
// out, with hyphens after the fourth, sixth, eighth and tenth bytes.
// format_uuid and format_uuid_v7 set the version and variant bits first and
// then call this for the text form.
//
pub fn format_uuid_bytes(bytes: *const [16]u8, out: *[36]u8) void {
    assert(bytes.len == 16);
    assert(out.len == 36);
    const hex_digits = "0123456789abcdef";
    var out_index: usize = 0;
    for (bytes, 0..) |byte, byte_index| {
        if (byte_index == 4 or byte_index == 6 or byte_index == 8 or byte_index == 10) {
            out[out_index] = '-';
            out_index += 1;
        }
        out[out_index] = hex_digits[byte >> 4];
        out[out_index + 1] = hex_digits[byte & 0x0f];
        out_index += 2;
    }
    assert(out_index == 36);
    assert(out[8] == '-' and out[13] == '-' and out[18] == '-' and out[23] == '-');
}

test {
    _ = @import("node-crypto-core.test.zig");
}
