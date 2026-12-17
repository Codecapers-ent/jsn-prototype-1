//
// Tests node-crypto.zig: the cipher table and its lookup, the name lists
// node gives, the export order, the constants table, the Web Crypto
// algorithm names and the JWK algorithm names. The algorithms themselves
// are tested in node-crypto-core.test.zig; the module surface is covered
// by the examples in examples/node/crypto and the compat checks.
//

const std = @import("std");
const node_crypto = @import("node-crypto.zig");
const core = @import("node-crypto-core.zig");

const testing = std.testing;

test "cipher_info_from_name finds implemented ciphers case-insensitively" {
    const gcm = node_crypto.cipher_info_from_name("aes-256-gcm").?;
    try testing.expectEqual(core.CipherMode.gcm, gcm.mode);
    try testing.expectEqual(@as(u32, 32), gcm.key_length);
    try testing.expectEqual(@as(u32, 12), gcm.iv_length);
    try testing.expectEqual(@as(u32, 901), gcm.nid);
    const upper = node_crypto.cipher_info_from_name("AES-128-CBC").?;
    try testing.expectEqual(@as(u32, 419), upper.nid);
    const alias = node_crypto.cipher_info_from_name("aes192").?;
    try testing.expectEqual(core.CipherMode.cbc, alias.mode);
    try testing.expectEqual(@as(u32, 24), alias.key_length);
    const chacha = node_crypto.cipher_info_from_name("chacha20-poly1305").?;
    try testing.expectEqual(@as(u32, 1018), chacha.nid);
    try testing.expectEqual(@as(u32, 0), chacha.block_size);
}

test "cipher_info_from_name gives null for other names" {
    try testing.expect(node_crypto.cipher_info_from_name("bogus") == null);
    try testing.expect(node_crypto.cipher_info_from_name("aes-256-xts") == null);
    try testing.expect(node_crypto.cipher_info_from_name("") == null);
}

test "every implemented cipher is in the list node gives" {
    for (node_crypto.cipher_infos) |info| {
        var listed = false;
        for (node_crypto.cipher_names) |name| {
            if (std.mem.eql(u8, name, info.name)) {
                listed = true;
            }
        }
        try testing.expect(listed);
        try testing.expect(info.key_length >= 16);
        try testing.expect(info.nid > 0);
    }
    try testing.expectEqual(@as(usize, 32), node_crypto.cipher_infos.len);
}

test "cipher_name_is_unimplemented tells listed ciphers from unknown ones" {
    try testing.expect(node_crypto.cipher_name_is_unimplemented("aes-256-xts"));
    try testing.expect(node_crypto.cipher_name_is_unimplemented("ARIA-128-CBC"));
    try testing.expect(!node_crypto.cipher_name_is_unimplemented("aes-256-gcm"));
    try testing.expect(!node_crypto.cipher_name_is_unimplemented("bogus"));
}

test "the name lists hold node's counts" {
    try testing.expectEqual(@as(usize, 81), node_crypto.hash_names.len);
    try testing.expectEqual(@as(usize, 165), node_crypto.cipher_names.len);
    try testing.expectEqual(@as(usize, 82), node_crypto.curve_names.len);
    try testing.expectEqual(@as(usize, 11), node_crypto.mac_names.len);
    try testing.expectEqual(@as(usize, 57), node_crypto.crypto_constants.len);
}

test "export_names holds node's keys in order" {
    try testing.expectEqual(@as(usize, 73), node_crypto.export_names.len);
    try testing.expectEqualStrings("argon2", node_crypto.export_names[0]);
    try testing.expectEqualStrings("createHash", node_crypto.export_names[9]);
    try testing.expectEqualStrings("constants", node_crypto.export_names[69]);
    try testing.expectEqualStrings("webcrypto", node_crypto.export_names[70]);
    try testing.expectEqualStrings("subtle", node_crypto.export_names[71]);
    try testing.expectEqualStrings("getRandomValues", node_crypto.export_names[72]);
}

test "web_hash_algorithm reads the four Web Crypto hashes" {
    try testing.expectEqual(core.HashAlgorithm.sha1, node_crypto.web_hash_algorithm("SHA-1").?);
    try testing.expectEqual(
        core.HashAlgorithm.sha256,
        node_crypto.web_hash_algorithm("sha-256").?,
    );
    try testing.expectEqual(
        core.HashAlgorithm.sha384,
        node_crypto.web_hash_algorithm("SHA-384").?,
    );
    try testing.expectEqual(
        core.HashAlgorithm.sha512,
        node_crypto.web_hash_algorithm("SHA-512").?,
    );
    try testing.expect(node_crypto.web_hash_algorithm("MD5") == null);
    try testing.expect(node_crypto.web_hash_algorithm("SHA-224") == null);
}
