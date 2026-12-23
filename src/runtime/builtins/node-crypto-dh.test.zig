//
// Tests node-crypto-dh.zig: the numbers on their own (security strength, the named groups, the
// public key check, key generation, the secret and the parameter check), then the classes through
// the native module harness, with node's results and errors in node's order.
//

const std = @import("std");
const bignum = @import("node-crypto-bignum.zig");
const crypto_test = @import("node-crypto.test.zig");
const dh = @import("node-crypto-dh.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const Managed = std.math.big.int.Managed;
const Setup = crypto_test.Setup;
const expect_error = crypto_test.expect_error;
const outcome_of_method = crypto_test.outcome_of_method;
const method = crypto_test.method;
const property = crypto_test.property;
const text = crypto_test.text;
const number = crypto_test.number;
const undefined_value = value_module.undefined_value;

//
// A random source for the tests: a counter, so each run draws the same bytes.
//
var counter: u8 = 0;

//
// Fills `buffer` from the test counter.
//
fn counting_fill(buffer: []u8) void {
    for (buffer) |*byte| {
        counter +%= 97;
        byte.* = counter;
    }
}

//
// Returns a Handle over the hexadecimal prime and generator, owned by the caller.
//
fn handle_of_hex(prime: []const u8, generator: []const u8) !dh.Handle {
    const gpa = testing.allocator;
    const prime_bytes = try dh.bytes_of_hex(gpa, prime);
    errdefer gpa.free(prime_bytes);
    const generator_bytes = try dh.bytes_of_hex(gpa, generator);
    return .{ .prime = prime_bytes, .generator = generator_bytes };
}

test "security_bits gives OpenSSL's strengths, by the standards' table and the formula" {
    try testing.expectEqual(@as(u32, 112), dh.security_bits(2048));
    try testing.expectEqual(@as(u32, 128), dh.security_bits(3072));
    try testing.expectEqual(@as(u32, 200), dh.security_bits(8192));
    try testing.expectEqual(@as(u32, 80), dh.security_bits(1024));
    try testing.expectEqual(@as(u32, 0), dh.security_bits(7));
    try testing.expectEqual(@as(u32, 1200), dh.security_bits(700000));
    // modp_1536's key length of 200 bits is at least twice its strength, so OpenSSL makes keys.
    try testing.expect(2 * dh.security_bits(1536) <= 200);
    try testing.expect(dh.security_bits(1536) > dh.security_bits(1024));
}

test "find_node_group takes node's group names in any case and leaves out the deprecated ones" {
    try testing.expectEqual(@as(u32, 225), dh.find_node_group("modp14").?.private_bits);
    try testing.expectEqual(@as(u32, 400), dh.find_node_group("MODP18").?.private_bits);
    try testing.expectEqualStrings("modp_3072", dh.find_node_group("Modp15").?.group.name);
    for ([_][]const u8{ "modp1", "modp2", "modp5", "modp19", "", "ffdhe2048" }) |name| {
        try testing.expectEqual(@as(?*const dh.NodeGroup, null), dh.find_node_group(name));
    }
}

test "named_group_of finds OpenSSL's named groups by prime and generator" {
    const gpa = testing.allocator;
    const prime = try dh.bytes_of_hex(gpa, dh.named_groups[6].prime);
    defer gpa.free(prime);
    try testing.expectEqualStrings("modp_2048", (try dh.named_group_of(gpa, prime, &.{2})).?.name);
    try testing.expectEqualStrings("modp_2048", (try dh.named_group_of(gpa, prime, &.{ 0, 2 })).?.name);
    try testing.expectEqual(@as(?*const dh.NamedGroup, null), try dh.named_group_of(gpa, prime, &.{3}));
    const rfc_prime = try dh.bytes_of_hex(gpa, dh.named_groups[11].prime);
    defer gpa.free(rfc_prime);
    const rfc_generator = try dh.bytes_of_hex(gpa, dh.named_groups[11].generator.?);
    defer gpa.free(rfc_generator);
    try testing.expectEqualStrings("dh_1024_160", (try dh.named_group_of(gpa, rfc_prime, rfc_generator)).?.name);
    try testing.expectEqual(@as(?*const dh.NamedGroup, null), try dh.named_group_of(gpa, rfc_prime, &.{2}));
    var order = try Managed.init(gpa);
    defer order.deinit();
    try dh.group_order(gpa, &dh.named_groups[11], &order);
    try testing.expectEqual(@as(usize, 160), order.bitCountAbs());
    try dh.group_order(gpa, &dh.named_groups[6], &order);
    try testing.expectEqual(@as(usize, 2047), order.bitCountAbs());
}

test "check_public_key refuses keys of 1 or less and of p - 1 or more" {
    const gpa = testing.allocator;
    var handle = try handle_of_hex("17", "05");
    defer handle.deinit(gpa);
    try testing.expectEqual(dh.PublicKeyCheck.too_small, try dh.check_public_key(gpa, &handle, &.{}));
    try testing.expectEqual(dh.PublicKeyCheck.too_small, try dh.check_public_key(gpa, &handle, &.{ 0, 1 }));
    try testing.expectEqual(dh.PublicKeyCheck.none, try dh.check_public_key(gpa, &handle, &.{2}));
    try testing.expectEqual(dh.PublicKeyCheck.none, try dh.check_public_key(gpa, &handle, &.{21}));
    try testing.expectEqual(dh.PublicKeyCheck.too_large, try dh.check_public_key(gpa, &handle, &.{22}));
    try testing.expectEqual(dh.PublicKeyCheck.too_large, try dh.check_public_key(gpa, &handle, &.{ 1, 0 }));
}

test "generate_keys makes keys of the length each kind of handle gives, and g^x mod p" {
    const gpa = testing.allocator;
    // A group handle: a private key of exactly the group's private bits.
    var group = try handle_of_hex(dh.named_groups[6].prime, "02");
    defer group.deinit(gpa);
    group.group_private_bits = 225;
    const public_key = try dh.generate_keys(gpa, &group, counting_fill);
    var private_key = try bignum.from_bytes(gpa, group.private_key.?);
    defer private_key.deinit();
    try testing.expectEqual(@as(usize, 225), private_key.bitCountAbs());
    var prime = try bignum.from_bytes(gpa, group.prime);
    defer prime.deinit();
    var generator = try Managed.initSet(gpa, 2);
    defer generator.deinit();
    var expected = try Managed.init(gpa);
    defer expected.deinit();
    try bignum.mod_pow(gpa, &expected, &generator, &private_key, &prime);
    const expected_bytes = try dh.bytes_of(gpa, &expected);
    defer gpa.free(expected_bytes);
    try testing.expectEqualSlices(u8, expected_bytes, public_key);
    // A second call keeps the private key and gives the same public key.
    const kept = try gpa.dupe(u8, group.private_key.?);
    defer gpa.free(kept);
    _ = try dh.generate_keys(gpa, &group, counting_fill);
    try testing.expectEqualSlices(u8, kept, group.private_key.?);

    // An OpenSSL key OpenSSL recognizes as modp_2048: a key below 2^225.
    var named = try handle_of_hex(dh.named_groups[6].prime, "02");
    defer named.deinit(gpa);
    named.named = &dh.named_groups[6];
    _ = try dh.generate_keys(gpa, &named, counting_fill);
    var named_key = try bignum.from_bytes(gpa, named.private_key.?);
    defer named_key.deinit();
    try testing.expect(named_key.bitCountAbs() <= 225);
    try testing.expect(!named_key.eqlZero());

    // Any other prime of 512 bits or more: a key of exactly bits(p) - 2 bits.
    var plain = try handle_of_hex(dh.named_groups[6].prime, "05");
    defer plain.deinit(gpa);
    _ = try dh.generate_keys(gpa, &plain, counting_fill);
    var plain_key = try bignum.from_bytes(gpa, plain.private_key.?);
    defer plain_key.deinit();
    try testing.expectEqual(@as(usize, 2046), plain_key.bitCountAbs());

    // OpenSSL makes no key for a prime below 512 bits, and keeps none.
    var small = try handle_of_hex("17", "05");
    defer small.deinit(gpa);
    try testing.expectError(error.Failed, dh.generate_keys(gpa, &small, counting_fill));
    try testing.expectEqual(@as(?[]u8, null), small.private_key);
    // With a private key set, the public key is computed for any odd prime: 5^22 mod 23 = 1.
    small.private_key = try gpa.dupe(u8, &.{22});
    try testing.expectEqualSlices(u8, &.{1}, try dh.generate_keys(gpa, &small, counting_fill));
    // An even prime fails, as Montgomery exponentiation does.
    var even = try handle_of_hex("0c", "05");
    defer even.deinit(gpa);
    even.private_key = try gpa.dupe(u8, &.{3});
    try testing.expectError(error.Failed, dh.generate_keys(gpa, &even, counting_fill));
}

test "compute_secret pads the secret to the prime's length and fails where OpenSSL does" {
    const gpa = testing.allocator;
    var group = try handle_of_hex(dh.named_groups[6].prime, "02");
    defer group.deinit(gpa);
    group.group_private_bits = 225;
    try testing.expectError(error.Failed, dh.compute_secret(gpa, &group, &.{3}));
    group.private_key = try gpa.dupe(u8, &.{1});
    const secret = try dh.compute_secret(gpa, &group, &.{ 1, 2 });
    defer gpa.free(secret);
    try testing.expectEqual(@as(usize, 256), secret.len);
    try testing.expectEqualSlices(u8, &.{ 1, 2 }, secret[254..]);
    try testing.expect(std.mem.allEqual(u8, secret[0..254], 0));

    // An OpenSSL key refuses a prime below 512 bits.
    var small = try handle_of_hex("17", "05");
    defer small.deinit(gpa);
    small.private_key = try gpa.dupe(u8, &.{22});
    try testing.expectError(error.Failed, dh.compute_secret(gpa, &small, &.{2}));
    // And a secret of 1: 4, a square, to the power of the group's order.
    var plain = try handle_of_hex(dh.named_groups[6].prime, "02");
    defer plain.deinit(gpa);
    var order = try Managed.init(gpa);
    defer order.deinit();
    try dh.group_order(gpa, &dh.named_groups[6], &order);
    plain.private_key = try dh.bytes_of(gpa, &order);
    try testing.expectError(error.Failed, dh.compute_secret(gpa, &plain, &.{4}));
    gpa.free(plain.private_key.?);
    plain.private_key = try gpa.dupe(u8, &.{5});
    const fine = try dh.compute_secret(gpa, &plain, &.{2});
    defer gpa.free(fine);
    try testing.expectEqual(@as(usize, 256), fine.len);
}

test "check gives DH_check's codes for parameters that are not a group" {
    const gpa = testing.allocator;
    const cases = [_]struct { []const u8, []const u8, u32 }{
        .{ "0b", "02", dh.CheckCode.modulus_too_small },
        .{ "0c", "02", dh.CheckCode.modulus_too_small | dh.CheckCode.p_not_prime },
        .{ "ff", "02", dh.CheckCode.modulus_too_small | dh.CheckCode.p_not_prime },
        .{ "", "02", dh.CheckCode.modulus_too_small | dh.CheckCode.p_not_prime | dh.CheckCode.not_suitable_generator },
        .{ "0b", "0a", dh.CheckCode.modulus_too_small | dh.CheckCode.not_suitable_generator },
        .{ "0b", "01", dh.CheckCode.modulus_too_small | dh.CheckCode.not_suitable_generator },
        .{ "0d", "02", dh.CheckCode.modulus_too_small | dh.CheckCode.p_not_safe_prime },
    };
    for (cases) |case| {
        var handle = try handle_of_hex(case[0], case[1]);
        defer handle.deinit(gpa);
        try testing.expectEqual(@as(?u32, case[2]), try dh.check(gpa, &handle, counting_fill));
    }
    var named = try handle_of_hex("0c", "02");
    defer named.deinit(gpa);
    named.named = &dh.named_groups[0];
    try testing.expectEqual(@as(?u32, 0), try dh.check(gpa, &named, counting_fill));
    var large = dh.Handle{ .prime = try gpa.alloc(u8, 4097), .generator = try gpa.dupe(u8, &.{2}) };
    defer large.deinit(gpa);
    @memset(large.prime, 0xff);
    try testing.expectEqual(@as(?u32, null), try dh.check(gpa, &large, counting_fill));
}

test "createDiffieHellman and getDiffieHellman agree on a secret, in node's encodings" {
    var setup: Setup = undefined;
    try setup.init();
    defer setup.deinit();
    const rt = setup.rt;
    const crypto = setup.crypto;
    const alice = try method(rt, crypto, "getDiffieHellman", &.{text(rt, "modp14")});
    const prime = try method(rt, alice, "getPrime", &.{});
    const bob = try method(rt, crypto, "createDiffieHellman", &.{prime});
    try crypto_test.expect_number(try property(rt, alice, "verifyError"), 0);
    try crypto_test.expect_number(try property(rt, bob, "verifyError"), 0);
    const alice_key = try method(rt, alice, "generateKeys", &.{text(rt, "hex")});
    const bob_key = try method(rt, bob, "generateKeys", &.{});
    const alice_secret = try method(rt, alice, "computeSecret", &.{ bob_key, undefined_value, text(rt, "base64") });
    const bob_secret = try method(rt, bob, "computeSecret", &.{ alice_key, text(rt, "hex"), text(rt, "base64") });
    const string = @import("../string.zig");
    try testing.expect(string.equals(rt, alice_secret, bob_secret));
    try crypto_test.expect_hex(&setup, try method(rt, alice, "getGenerator", &.{}), "02");
    const constructor = try property(rt, crypto, "DiffieHellmanGroup");
    try testing.expect(try method(rt, crypto, "getDiffieHellman", &.{text(rt, "MODP15")}) != undefined_value);
    try testing.expectEqual(try property(rt, crypto, "getDiffieHellman"), try property(rt, crypto, "createDiffieHellmanGroup"));
    _ = constructor;
}

test "createDiffieHellman and getDiffieHellman throw node's errors in node's order" {
    var setup: Setup = undefined;
    try setup.init();
    defer setup.deinit();
    const rt = setup.rt;
    const crypto = setup.crypto;
    try expect_error(rt, try outcome_of_method(rt, crypto, "createDiffieHellman", &.{number(1)}), "Error", "ERR_OSSL_DH_MODULUS_TOO_SMALL", "error:0280007E:Diffie-Hellman routines::modulus too small");
    try expect_error(rt, try outcome_of_method(rt, crypto, "createDiffieHellman", &.{ number(512), number(1) }), "Error", "ERR_OSSL_DH_BAD_GENERATOR", "error:02800065:Diffie-Hellman routines::bad generator");
    try expect_error(rt, try outcome_of_method(rt, crypto, "createDiffieHellman", &.{ number(512), text(rt, "zz") }), "TypeError", "ERR_INVALID_ARG_TYPE", "Second argument must be an int32");
    try expect_error(rt, try outcome_of_method(rt, crypto, "createDiffieHellman", &.{number(100)}), "TypeError", "ERR_INVALID_ARG_VALUE", "Invalid DH parameters");
    try expect_error(rt, try outcome_of_method(rt, crypto, "createDiffieHellman", &.{number(1.5)}), "RangeError", "ERR_OUT_OF_RANGE", "The value of \"sizeOrKey\" is out of range. It must be an integer. Received 1.5");
    const eleven = try crypto_test.buffer_of(&setup, &.{11});
    // createDiffieHellman(100) left OpenSSL's error on the queue, so node reports that one first,
    // with the bad generator in opensslErrorStack; the next error is its own.
    const stale = try outcome_of_method(rt, crypto, "createDiffieHellman", &.{ eleven, number(1) });
    try expect_error(rt, stale, "Error", "ERR_OSSL_DH_MODULUS_TOO_SMALL", "error:0280007E:Diffie-Hellman routines::modulus too small");
    const stack = try property(rt, stale.thrown, "opensslErrorStack");
    try crypto_test.expect_text(rt, try property(rt, stack, "0"), "error:02800065:Diffie-Hellman routines::bad generator");
    try expect_error(rt, try outcome_of_method(rt, crypto, "createDiffieHellman", &.{ eleven, number(1) }), "Error", "ERR_OSSL_DH_BAD_GENERATOR", "error:02800065:Diffie-Hellman routines::bad generator");
    const one = try crypto_test.buffer_of(&setup, &.{1});
    try expect_error(rt, try outcome_of_method(rt, crypto, "createDiffieHellman", &.{ eleven, one }), "Error", "ERR_OSSL_DH_BAD_GENERATOR", "error:02800065:Diffie-Hellman routines::bad generator");
    const small = try method(rt, crypto, "createDiffieHellman", &.{eleven});
    try crypto_test.expect_number(try property(rt, small, "verifyError"), 128);
    try expect_error(rt, try outcome_of_method(rt, small, "generateKeys", &.{}), "Error", "ERR_CRYPTO_OPERATION_FAILED", "Key generation failed");
    try expect_error(rt, try outcome_of_method(rt, small, "getPublicKey", &.{}), "Error", "ERR_CRYPTO_INVALID_STATE", "No public key - did you forget to generate one?");
    try expect_error(rt, try outcome_of_method(rt, small, "getPrivateKey", &.{}), "Error", "ERR_CRYPTO_INVALID_STATE", "No private key - did you forget to generate one?");
    try expect_error(rt, try outcome_of_method(rt, crypto, "getDiffieHellman", &.{text(rt, "modp1")}), "Error", "ERR_CRYPTO_UNKNOWN_DH_GROUP", "Unknown DH group");
    try expect_error(rt, try outcome_of_method(rt, crypto, "getDiffieHellman", &.{number(5)}), "TypeError", "ERR_INVALID_ARG_TYPE", "Group name must be a string");
    const group = try method(rt, crypto, "getDiffieHellman", &.{text(rt, "modp14")});
    _ = try method(rt, group, "generateKeys", &.{});
    try expect_error(rt, try outcome_of_method(rt, group, "computeSecret", &.{one}), "RangeError", "ERR_CRYPTO_INVALID_KEYLEN", "Supplied key is too small");
    try expect_error(rt, try outcome_of_method(rt, group, "computeSecret", &.{try method(rt, group, "getPrime", &.{})}), "RangeError", "ERR_CRYPTO_INVALID_KEYLEN", "Supplied key is too large");
    try expect_error(rt, try outcome_of_method(rt, group, "computeSecret", &.{number(1)}), "TypeError", "ERR_INVALID_ARG_TYPE", "The \"key\" argument must be of type string or an instance of ArrayBuffer, Buffer, TypedArray, or DataView. Received type number (1)");
}

test "setPublicKey and setPrivateKey set the keys, and generateKeys keeps a set private key" {
    var setup: Setup = undefined;
    try setup.init();
    defer setup.deinit();
    const rt = setup.rt;
    const crypto = setup.crypto;
    const group = try method(rt, crypto, "getDiffieHellman", &.{text(rt, "modp14")});
    const prime = try method(rt, group, "getPrime", &.{});
    const made = try method(rt, crypto, "createDiffieHellman", &.{ prime, number(2) });
    try testing.expectEqual(made, try method(rt, made, "setPrivateKey", &.{try crypto_test.buffer_of(&setup, &.{9})}));
    try expect_error(rt, try outcome_of_method(rt, made, "getPublicKey", &.{}), "Error", "ERR_CRYPTO_INVALID_STATE", "No public key - did you forget to generate one?");
    _ = try method(rt, made, "setPublicKey", &.{try crypto_test.buffer_of(&setup, &.{1})});
    try crypto_test.expect_text(rt, try method(rt, made, "generateKeys", &.{text(rt, "hex")}), "0200");
    try crypto_test.expect_text(rt, try method(rt, made, "getPrivateKey", &.{text(rt, "hex")}), "09");
    try crypto_test.expect_text(rt, try method(rt, made, "getPrime", &.{text(rt, "hex")}), dh.named_groups[6].prime);
    try testing.expectEqual(undefined_value, try property(rt, group, "setPublicKey"));
}

test "generate_ffc_private_key fails where OpenSSL's ossl_ffc_generate_private_key does" {
    const gpa = testing.allocator;
    var order = try Managed.initSet(gpa, 1);
    defer order.deinit();
    try order.shiftLeft(&order, 200);
    var made = try Managed.init(gpa);
    defer made.deinit();
    // No strength, a length below twice the strength, and one above the order's bits fail.
    try testing.expectError(error.Failed, dh.generate_ffc_private_key(gpa, &made, &order, 0, 0, 0, counting_fill));
    try testing.expectError(error.Failed, dh.generate_ffc_private_key(gpa, &made, &order, 100, 0, 80, counting_fill));
    try testing.expectError(error.Failed, dh.generate_ffc_private_key(gpa, &made, &order, 202, 0, 80, counting_fill));
    // A given length wins over the key length, which wins over twice the strength.
    try dh.generate_ffc_private_key(gpa, &made, &order, 170, 0, 80, counting_fill);
    try testing.expect(made.bitCountAbs() <= 170 and !made.eqlZero());
    try dh.generate_ffc_private_key(gpa, &made, &order, 0, 180, 80, counting_fill);
    try testing.expect(made.bitCountAbs() <= 180);
    try dh.generate_ffc_private_key(gpa, &made, &order, 0, 0, 80, counting_fill);
    try testing.expect(made.bitCountAbs() <= 160);
    // A bound of the order itself when 2^N is above it: N equal to the order's bits.
    var small_order = try Managed.initSet(gpa, 1000003);
    defer small_order.deinit();
    try dh.generate_ffc_private_key(gpa, &made, &small_order, 20, 0, 10, counting_fill);
    try testing.expect(made.order(small_order) == .lt);
}

test "the small helpers: minimal bytes, number equality, hex, int32 and the generator's add and rem" {
    const gpa = testing.allocator;
    try testing.expectEqualSlices(u8, &.{ 1, 0 }, dh.minimal(&.{ 0, 0, 1, 0 }));
    try testing.expectEqualSlices(u8, &.{}, dh.minimal(&.{ 0, 0 }));
    try testing.expect(dh.same_number(&.{ 0, 5 }, &.{5}));
    try testing.expect(dh.same_number(&.{}, &.{0}));
    try testing.expect(!dh.same_number(&.{5}, &.{6}));
    const bytes = try dh.bytes_of_hex(gpa, "00ff10");
    defer gpa.free(bytes);
    try testing.expectEqualSlices(u8, &.{ 0, 0xff, 0x10 }, bytes);
    var zero = try Managed.init(gpa);
    defer zero.deinit();
    const none = try dh.bytes_of(gpa, &zero);
    defer gpa.free(none);
    try testing.expectEqual(@as(usize, 0), none.len);
    try testing.expect(dh.is_int32(number(-2147483648)));
    try testing.expect(dh.is_int32(number(-0.0)));
    try testing.expect(!dh.is_int32(number(2147483648)));
    try testing.expect(!dh.is_int32(number(1.5)));
    try testing.expect(!dh.is_int32(undefined_value));
    try testing.expectEqual(@as(u8, 24), dh.generator_add_rem(2)[0]);
    try testing.expectEqual(@as(u8, 59), dh.generator_add_rem(5)[1]);
    try testing.expectEqual(@as(u8, 11), dh.generator_add_rem(7)[1]);
    try testing.expectEqual(@as(u8, 12), dh.generator_add_rem(3)[0]);
}

test "createDiffieHellman reads its arguments as node's DiffieHellman does" {
    var setup: Setup = undefined;
    try setup.init();
    defer setup.deinit();
    const rt = setup.rt;
    const crypto = setup.crypto;
    // Called without new, DiffieHellman and DiffieHellmanGroup make an instance.
    const constructor = try property(rt, crypto, "DiffieHellman");
    const plain = crypto_test.outcome_of_call(rt, constructor, undefined_value, &.{try crypto_test.buffer_of(&setup, &.{11})});
    try testing.expect(plain == .value);
    try crypto_test.expect_text(rt, try method(rt, plain.value, "getPrime", &.{text(rt, "hex")}), "0b");
    const group_constructor = try property(rt, crypto, "DiffieHellmanGroup");
    const group = crypto_test.outcome_of_call(rt, group_constructor, undefined_value, &.{text(rt, "modp16")});
    try testing.expect(group == .value);
    try crypto_test.expect_number(try property(rt, group.value, "verifyError"), 0);
    // A key string in an encoding, a generator string in its own, and 'buffer' read as utf8.
    const hex = try method(rt, crypto, "createDiffieHellman", &.{ text(rt, "0b"), text(rt, "hex"), text(rt, "05"), text(rt, "hex") });
    try crypto_test.expect_text(rt, try method(rt, hex, "getGenerator", &.{text(rt, "hex")}), "05");
    const as_buffer = try method(rt, crypto, "createDiffieHellman", &.{ text(rt, "0b"), text(rt, "buffer") });
    try crypto_test.expect_text(rt, try method(rt, as_buffer, "getPrime", &.{text(rt, "hex")}), "3062");
    // An encoding Buffer does not know is the generator, and the generator's encoding moves up.
    const shifted = try method(rt, crypto, "createDiffieHellman", &.{ text(rt, "0b"), text(rt, "zzz"), number(5) });
    try crypto_test.expect_text(rt, try method(rt, shifted, "getPrime", &.{text(rt, "hex")}), "3062");
    try crypto_test.expect_text(rt, try method(rt, shifted, "getGenerator", &.{text(rt, "hex")}), "7a7a7a");
    // A falsy generator is 2, and a number generator is checked as an int32.
    const zero_generator = try method(rt, crypto, "createDiffieHellman", &.{ try crypto_test.buffer_of(&setup, &.{11}), number(0) });
    try crypto_test.expect_text(rt, try method(rt, zero_generator, "getGenerator", &.{text(rt, "hex")}), "02");
    try expect_error(rt, try outcome_of_method(rt, crypto, "createDiffieHellman", &.{ try crypto_test.buffer_of(&setup, &.{11}), number(2.5) }), "RangeError", "ERR_OUT_OF_RANGE", null);
    try expect_error(rt, try outcome_of_method(rt, crypto, "createDiffieHellman", &.{ try crypto_test.buffer_of(&setup, &.{11}), value_module.true_value }), "TypeError", "ERR_INVALID_ARG_TYPE", null);
    try expect_error(rt, try outcome_of_method(rt, crypto, "createDiffieHellman", &.{value_module.null_value}), "TypeError", "ERR_INVALID_ARG_TYPE", null);
    try expect_error(rt, try outcome_of_method(rt, crypto, "createDiffieHellman", &.{number(10001)}), "TypeError", "ERR_INVALID_ARG_VALUE", "Invalid DH parameters");
    // A generator given as bytes: 0 or 1 is bad, and at or above a prime of 512 bits or more too.
    try expect_error(rt, try outcome_of_method(rt, crypto, "createDiffieHellman", &.{ try crypto_test.buffer_of(&setup, &.{11}), try crypto_test.buffer_of(&setup, &.{ 0, 0 }) }), "Error", null, null);
    const prime = try method(rt, try method(rt, crypto, "getDiffieHellman", &.{text(rt, "modp14")}), "getPrime", &.{});
    try expect_error(rt, try outcome_of_method(rt, crypto, "createDiffieHellman", &.{ prime, prime }), "Error", "ERR_OSSL_DH_BAD_GENERATOR", null);
    // A long generator is fine below the prime.
    const long_generator = try crypto_test.buffer_of(&setup, &.{ 1, 2, 3, 4, 5, 6, 7, 8, 9 });
    const long = try method(rt, crypto, "createDiffieHellman", &.{ prime, long_generator });
    try crypto_test.expect_text(rt, try method(rt, long, "getGenerator", &.{text(rt, "hex")}), "010203040506070809");
}

test "a size makes a safe prime of that many bits with the generator's remainder" {
    var setup: Setup = undefined;
    try setup.init();
    defer setup.deinit();
    const rt = setup.rt;
    const crypto = setup.crypto;
    const made = try method(rt, crypto, "createDiffieHellman", &.{ number(512), number(5) });
    try crypto_test.expect_number(try property(rt, made, "verifyError"), 0);
    const prime = try method(rt, made, "getPrime", &.{});
    try crypto_test.expect_number(try property(rt, prime, "length"), 64);
    try crypto_test.expect_text(rt, try method(rt, made, "getGenerator", &.{text(rt, "hex")}), "05");
    // 59 modulo 60: the last byte's remainder modulo 4 is 3 and the prime is odd.
    const last = try property(rt, prime, "63");
    try testing.expectEqual(@as(f64, 3), @mod(value_module.to_number_unchecked(last), 4));
    const keys = try method(rt, made, "generateKeys", &.{});
    try testing.expect(value_module.to_number_unchecked(try property(rt, keys, "length")) <= 64);
}

test "the handles check their receiver and the methods read this[kHandle] as node's do" {
    var setup: Setup = undefined;
    try setup.init();
    defer setup.deinit();
    const rt = setup.rt;
    const crypto = setup.crypto;
    const object = @import("../object.zig");
    const made = try method(rt, crypto, "getDiffieHellman", &.{text(rt, "modp14")});
    const symbols = try method(rt, try property(rt, try @import("node-shared.zig").read_global(rt, "Object"), "getOwnPropertySymbols"), "call", &.{ undefined_value, made });
    const key = try property(rt, symbols, "0");
    const handle = try object.get_property(rt, made, key);
    const handle_prototype = try object.get_prototype_of(rt, handle);
    const generate = try property(rt, handle_prototype, "generateKeys");
    try expect_error(rt, crypto_test.outcome_of_call(rt, generate, object.create_plain_object(rt), &.{}), "TypeError", null, "Illegal invocation");
    const descriptor_owner = try property(rt, try @import("node-shared.zig").read_global(rt, "Object"), "getOwnPropertyDescriptor");
    const descriptor = try function_call(rt, descriptor_owner, &.{ handle, text(rt, "verifyError") });
    const getter = try property(rt, descriptor, "get");
    try expect_error(rt, crypto_test.outcome_of_call(rt, getter, object.create_plain_object(rt), &.{}), "TypeError", null, "Illegal invocation");
    const prototype = try property(rt, try property(rt, crypto, "DiffieHellman"), "prototype");
    const public_method = try property(rt, prototype, "getPrime");
    try expect_error(rt, crypto_test.outcome_of_call(rt, public_method, object.create_plain_object(rt), &.{}), "TypeError", null, "Cannot read properties of undefined (reading 'getPrime')");
    try expect_error(rt, crypto_test.outcome_of_call(rt, public_method, value_module.null_value, &.{}), "TypeError", null, "Cannot read properties of null (reading 'Symbol(kHandle)')");
    const fake = object.create_plain_object(rt);
    try object.set_property(rt, fake, key, object.create_plain_object(rt));
    try expect_error(rt, crypto_test.outcome_of_call(rt, public_method, fake, &.{}), "TypeError", null, "this[kHandle].getPrime is not a function");
    // The binding's constructor needs its two arguments, and getPrime's encoding 'buffer' gives the Buffer.
    const group_binding = try property(rt, handle_prototype, "constructor");
    try expect_error(rt, crypto_test.outcome_of_construct(rt, group_binding, &.{number(512)}), "TypeError", "ERR_INVALID_ARG_TYPE", "Group name must be a string");
    const plain = try method(rt, crypto, "createDiffieHellman", &.{try crypto_test.buffer_of(&setup, &.{11})});
    const plain_handle = try object.get_property(rt, plain, key);
    const binding = try property(rt, try object.get_prototype_of(rt, plain_handle), "constructor");
    try expect_error(rt, crypto_test.outcome_of_construct(rt, binding, &.{number(512)}), "TypeError", "ERR_MISSING_ARGS", "Constructor must have two arguments");
    const prime_buffer = try method(rt, made, "getPrime", &.{text(rt, "buffer")});
    try crypto_test.expect_number(try property(rt, prime_buffer, "length"), 256);
    // A secret from an ArrayBuffer, and a prime too large to check.
    const other = try method(rt, crypto, "getDiffieHellman", &.{text(rt, "modp14")});
    const other_key = try method(rt, other, "generateKeys", &.{});
    _ = try method(rt, made, "generateKeys", &.{});
    const uint8_array = try @import("node-shared.zig").read_global(rt, "Uint8Array");
    const copied = try @import("../function.zig").construct(rt, uint8_array, &.{other_key}, uint8_array);
    const secret = try method(rt, made, "computeSecret", &.{try property(rt, copied, "buffer")});
    try testing.expect(value_module.is_object(secret));
    const huge = try crypto_test.buffer_of(&setup, &([_]u8{0xff} ** 4097));
    try expect_error(rt, try outcome_of_method(rt, crypto, "createDiffieHellman", &.{huge}), "Error", "ERR_CRYPTO_OPERATION_FAILED", "Checking DH parameters failed");
}

//
// Calls `callee` with an undefined this and `arguments`.
//
fn function_call(rt: *@import("../runtime-state.zig").Runtime, callee: value_module.Value, arguments: []const value_module.Value) !value_module.Value {
    const function = @import("../function.zig");
    return function.call(rt, callee, undefined_value, arguments);
}
