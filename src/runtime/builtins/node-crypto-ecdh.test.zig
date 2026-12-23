//
// Tests node-crypto-ecdh.zig: curve names as OBJ_sn2nid reads them, the key checks and the secret
// on their own, then createECDH, the ECDH class and ECDH.convertKey through the native module
// harness, with the keys, encodings, secrets and errors node v26 gave for them.
//

const std = @import("std");
const crypto_test = @import("node-crypto.test.zig");
const ec = @import("node-crypto-ec.zig");
const ecdh = @import("node-crypto-ecdh.zig");
const node_shared = @import("node-shared.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const Setup = crypto_test.Setup;
const expect_error = crypto_test.expect_error;
const outcome_of_method = crypto_test.outcome_of_method;
const method = crypto_test.method;
const property = crypto_test.property;
const text = crypto_test.text;
const number = crypto_test.number;
const undefined_value = value_module.undefined_value;

//
// node's keys on prime256v1: a private key, its public key in each form, a second public key
// and the secret the first key computes with it.
//
const private_a = "8f6a2bdef972cbf7c6c0eb8470e5befc78c8cc63abb48fdbf0575a8594631219";
const public_a = "04d6f65bd86f244b59f854fbceaf4d2518cfe4e9de4830c9c33972c4b08344b6c911ede9f966b1a9febac471461df5c9509ffffd972445f5f4be69dd7c05441227";
const compressed_a = "03d6f65bd86f244b59f854fbceaf4d2518cfe4e9de4830c9c33972c4b08344b6c9";
const hybrid_a = "07d6f65bd86f244b59f854fbceaf4d2518cfe4e9de4830c9c33972c4b08344b6c911ede9f966b1a9febac471461df5c9509ffffd972445f5f4be69dd7c05441227";
const public_b = "042c90198e60644b2d63696394575814a6522ae40dd10566bf85d63e69094351250d089756b4918f2a3fd227f4e1bed5637b2f2fe3d2a03f2330b398d8f3e68196";
const secret = "babec4acdf0d4be516c191f42a350794bbdf9ff945436611e1508ffe35b1b45e";

test "curve names are looked up as OBJ_sn2nid reads a C string" {
    try testing.expect(ecdh.lookup_curve("prime256v1") == .curve);
    try testing.expect(ecdh.lookup_curve("prime256v1\x00zz") == .curve);
    try testing.expect(ecdh.lookup_curve("SHA256") == .not_a_curve);
    try testing.expect(ecdh.lookup_curve("sha256") == .not_an_object);
    try testing.expect(ecdh.lookup_curve("") == .not_an_object);
}

test "form_of reads the number getFormat gives" {
    try testing.expectEqual(ec.Form.compressed, ecdh.form_of(number(2)));
    try testing.expectEqual(ec.Form.hybrid, ecdh.form_of(number(6)));
    try testing.expectEqual(ec.Form.uncompressed, ecdh.form_of(number(4)));
}

test "check_key and compute_secret refuse what ncrypto refuses" {
    const curve = ec.find_curve("prime256v1").?;
    const group = ec.init(curve);
    const key_value = ec.from_bytes(&[_]u8{7});
    const point = ec.multiply_secret(&group, key_value, ec.generator(&group));
    var key: ecdh.Key = .{ .curve = curve, .private_key = key_value, .public_key = point };
    try testing.expect(ecdh.check_key(&key));
    try testing.expect(ecdh.check_key(&.{ .curve = curve }));
    var wrong = key;
    wrong.public_key = ec.generator(&group);
    try testing.expect(!ecdh.check_key(&wrong));
    var off = key;
    off.public_key.?.y = ec.fp_add(&group, point.y, group.one);
    try testing.expect(!ecdh.check_key(&off));
    var out_of_range = key;
    out_of_range.private_key = group.n;
    try testing.expect(!ecdh.check_key(&out_of_range));
    try testing.expect(!ecdh.check_key(&.{ .curve = ec.find_curve("SM2").? }));
    var out: [32]u8 = undefined;
    try testing.expect(ecdh.compute_secret(&key, ec.generator(&group), &out));
    try testing.expect(!ecdh.compute_secret(&.{ .curve = curve }, ec.generator(&group), &out));
    try testing.expect(!ecdh.compute_secret(&key, .{ .infinity = true }, &out));
    var sm2_key = key;
    sm2_key.curve = ec.find_curve("SM2").?;
    try testing.expect(!ecdh.compute_secret(&sm2_key, ec.generator(&group), &out));
}

test "createECDH sets a private key and gives node's public keys and secret" {
    var setup: Setup = undefined;
    try setup.init();
    defer setup.deinit();
    const rt = setup.rt;
    const crypto = setup.crypto;
    const made = try method(rt, crypto, "createECDH", &.{text(rt, "prime256v1")});
    const returned = try method(rt, made, "setPrivateKey", &.{ text(rt, private_a), text(rt, "hex") });
    try testing.expectEqual(made, returned);
    try crypto_test.expect_text(rt, try method(rt, made, "getPrivateKey", &.{text(rt, "hex")}), private_a);
    try crypto_test.expect_text(rt, try method(rt, made, "getPublicKey", &.{text(rt, "hex")}), public_a);
    try crypto_test.expect_text(rt, try method(rt, made, "getPublicKey", &.{ text(rt, "hex"), text(rt, "uncompressed") }), public_a);
    try crypto_test.expect_text(rt, try method(rt, made, "getPublicKey", &.{ text(rt, "hex"), text(rt, "compressed") }), compressed_a);
    try crypto_test.expect_text(rt, try method(rt, made, "getPublicKey", &.{ text(rt, "hex"), text(rt, "hybrid") }), hybrid_a);
    try crypto_test.expect_text(rt, try method(rt, made, "computeSecret", &.{ text(rt, public_b), text(rt, "hex"), text(rt, "hex") }), secret);
    const buffer = try method(rt, made, "getPublicKey", &.{});
    try crypto_test.expect_number(try property(rt, buffer, "length"), 65);
    // A key with leading zero bytes is read as its number, and getPrivateKey gives it unpadded.
    var long: [101]u8 = @splat(0);
    long[100] = 1;
    _ = try method(rt, made, "setPrivateKey", &.{try crypto_test.buffer_of(&setup, &long)});
    try crypto_test.expect_text(rt, try method(rt, made, "getPrivateKey", &.{text(rt, "hex")}), "01");
    try crypto_test.expect_text(rt, try method(rt, made, "getPublicKey", &.{ text(rt, "hex"), text(rt, "compressed") }), "036b17d1f2e12c4247f8bce6e563a440f277037d812deb33a0f4a13945d898c296");
    // A curve name is read up to a NUL, as OBJ_sn2nid reads it.
    const truncated = try method(rt, crypto, "createECDH", &.{text(rt, "prime256v1\x00zz")});
    _ = try method(rt, truncated, "setPrivateKey", &.{try crypto_test.buffer_of(&setup, &.{1})});
    try crypto_test.expect_text(rt, try method(rt, truncated, "getPublicKey", &.{ text(rt, "hex"), text(rt, "compressed") }), "036b17d1f2e12c4247f8bce6e563a440f277037d812deb33a0f4a13945d898c296");
}

test "generated keys agree on a secret and generateKeys gives the public key in its format" {
    var setup: Setup = undefined;
    try setup.init();
    defer setup.deinit();
    const rt = setup.rt;
    const crypto = setup.crypto;
    for ([_][]const u8{ "secp256k1", "sect163k1" }) |name| {
        const first = try method(rt, crypto, "createECDH", &.{text(rt, name)});
        const second = try method(rt, crypto, "createECDH", &.{text(rt, name)});
        const first_public = try method(rt, first, "generateKeys", &.{});
        const second_public = try method(rt, second, "generateKeys", &.{ text(rt, "hex"), text(rt, "compressed") });
        try testing.expect(value_module.is_string(second_public));
        const one = try method(rt, first, "computeSecret", &.{ second_public, text(rt, "hex"), text(rt, "hex") });
        const two = try method(rt, second, "computeSecret", &.{ first_public, undefined_value, text(rt, "hex") });
        try testing.expect(value_module.is_string(one));
        try testing.expect(@import("../conversions.zig").same_value(rt, one, two));
    }
}

test "ECDH throws node's errors in node's order" {
    var setup: Setup = undefined;
    try setup.init();
    defer setup.deinit();
    const rt = setup.rt;
    const crypto = setup.crypto;
    try expect_error(rt, try outcome_of_method(rt, crypto, "createECDH", &.{}), "TypeError", "ERR_INVALID_ARG_TYPE", null);
    try expect_error(rt, try outcome_of_method(rt, crypto, "createECDH", &.{number(5)}), "TypeError", "ERR_INVALID_ARG_TYPE", null);
    try expect_error(rt, try outcome_of_method(rt, crypto, "createECDH", &.{text(rt, "nope")}), "TypeError", "ERR_CRYPTO_INVALID_CURVE", "Invalid EC curve name");
    try expect_error(rt, try outcome_of_method(rt, crypto, "createECDH", &.{text(rt, "SHA256")}), "Error", "ERR_CRYPTO_OPERATION_FAILED", "Failed to create key using named curve");
    const fresh = try method(rt, crypto, "createECDH", &.{text(rt, "prime256v1")});
    try expect_error(rt, try outcome_of_method(rt, fresh, "getPublicKey", &.{}), "Error", "ERR_CRYPTO_OPERATION_FAILED", "Failed to get ECDH public key");
    try expect_error(rt, try outcome_of_method(rt, fresh, "getPrivateKey", &.{}), "Error", "ERR_CRYPTO_OPERATION_FAILED", "Failed to get ECDH private key");
    try expect_error(rt, try outcome_of_method(rt, fresh, "computeSecret", &.{ text(rt, public_b), text(rt, "hex") }), "Error", "ERR_CRYPTO_OPERATION_FAILED", "Failed to compute ECDH key");
    try expect_error(rt, try outcome_of_method(rt, fresh, "getPublicKey", &.{ value_module.null_value, text(rt, "x") }), "TypeError", "ERR_CRYPTO_ECDH_INVALID_FORMAT", "Invalid ECDH format: x");
    try expect_error(rt, try outcome_of_method(rt, fresh, "getPublicKey", &.{ value_module.null_value, number(5) }), "TypeError", "ERR_CRYPTO_ECDH_INVALID_FORMAT", "Invalid ECDH format: 5");
    try expect_error(rt, try outcome_of_method(rt, fresh, "setPrivateKey", &.{try crypto_test.buffer_of(&setup, &.{})}), "RangeError", "ERR_CRYPTO_INVALID_KEYTYPE", "Private key is not valid for specified curve.");
    const too_long: [80]u8 = @splat(1);
    try expect_error(rt, try outcome_of_method(rt, fresh, "setPrivateKey", &.{try crypto_test.buffer_of(&setup, &too_long)}), "RangeError", "ERR_CRYPTO_INVALID_KEYTYPE", null);
    _ = try method(rt, fresh, "generateKeys", &.{});
    try expect_error(rt, try outcome_of_method(rt, fresh, "computeSecret", &.{try crypto_test.buffer_of(&setup, &.{0})}), "Error", "ERR_CRYPTO_OPERATION_FAILED", "Failed to compute ECDH key");
    try expect_error(rt, try outcome_of_method(rt, fresh, "computeSecret", &.{try crypto_test.buffer_of(&setup, &.{ 5, 1, 2 })}), "Error", "ERR_CRYPTO_ECDH_INVALID_PUBLIC_KEY", "Public key is not valid for specified curve");
    try expect_error(rt, try outcome_of_method(rt, fresh, "computeSecret", &.{number(1)}), "TypeError", "ERR_INVALID_ARG_TYPE", null);
    // OpenSSL takes no SM2 key for ECDH: a fresh or set key is not a valid pair, and a generated
    // pair, which is taken as valid, cannot compute a secret.
    const sm2 = try method(rt, crypto, "createECDH", &.{text(rt, "SM2")});
    const sm2_other = try method(rt, crypto, "createECDH", &.{text(rt, "SM2")});
    const sm2_public = try method(rt, sm2_other, "generateKeys", &.{});
    try expect_error(rt, try outcome_of_method(rt, sm2, "computeSecret", &.{sm2_public}), "RangeError", "ERR_CRYPTO_INVALID_KEYPAIR", "Invalid key pair");
    _ = try method(rt, sm2, "setPrivateKey", &.{try crypto_test.buffer_of(&setup, &.{1})});
    try expect_error(rt, try outcome_of_method(rt, sm2, "computeSecret", &.{sm2_public}), "RangeError", "ERR_CRYPTO_INVALID_KEYPAIR", "Invalid key pair");
    _ = try method(rt, sm2, "generateKeys", &.{});
    try expect_error(rt, try outcome_of_method(rt, sm2, "computeSecret", &.{sm2_public}), "Error", "ERR_CRYPTO_OPERATION_FAILED", "Failed to compute ECDH key");
}

test "ECDH.convertKey converts between forms and throws node's errors" {
    var setup: Setup = undefined;
    try setup.init();
    defer setup.deinit();
    const rt = setup.rt;
    const crypto = setup.crypto;
    const constructor = try property(rt, crypto, "ECDH");
    try crypto_test.expect_text(rt, try method(rt, constructor, "convertKey", &.{ text(rt, public_a), text(rt, "prime256v1"), text(rt, "hex"), text(rt, "hex"), text(rt, "compressed") }), compressed_a);
    try crypto_test.expect_text(rt, try method(rt, constructor, "convertKey", &.{ text(rt, compressed_a), text(rt, "prime256v1"), text(rt, "hex"), text(rt, "hex"), text(rt, "hybrid") }), hybrid_a);
    try crypto_test.expect_text(rt, try method(rt, constructor, "convertKey", &.{ text(rt, compressed_a), text(rt, "prime256v1"), text(rt, "hex"), text(rt, "hex") }), public_a);
    try crypto_test.expect_text(rt, try method(rt, constructor, "convertKey", &.{ try crypto_test.buffer_of(&setup, &.{}), text(rt, "prime256v1"), text(rt, "buffer"), text(rt, "hex") }), "");
    try crypto_test.expect_text(rt, try method(rt, constructor, "convertKey", &.{ try crypto_test.buffer_of(&setup, &.{0}), text(rt, "prime256v1"), undefined_value, text(rt, "hex") }), "00");
    try expect_error(rt, try outcome_of_method(rt, constructor, "convertKey", &.{ try crypto_test.buffer_of(&setup, &.{1}), text(rt, "prime256v1") }), "Error", "ERR_CRYPTO_OPERATION_FAILED", "Failed to convert Buffer to EC_POINT");
    try expect_error(rt, try outcome_of_method(rt, constructor, "convertKey", &.{ try crypto_test.buffer_of(&setup, &.{4}), text(rt, "SHA256") }), "Error", "ERR_CRYPTO_OPERATION_FAILED", "Failed to get EC_GROUP");
    try expect_error(rt, try outcome_of_method(rt, constructor, "convertKey", &.{ try crypto_test.buffer_of(&setup, &.{4}), text(rt, "sha256") }), "TypeError", "ERR_CRYPTO_INVALID_CURVE", "Invalid EC curve name");
    try expect_error(rt, try outcome_of_method(rt, constructor, "convertKey", &.{ try crypto_test.buffer_of(&setup, &.{0}), number(5) }), "TypeError", "ERR_INVALID_ARG_TYPE", null);
    try expect_error(rt, try outcome_of_method(rt, constructor, "convertKey", &.{ number(5), text(rt, "prime256v1") }), "TypeError", "ERR_INVALID_ARG_TYPE", null);
    try expect_error(rt, try outcome_of_method(rt, constructor, "convertKey", &.{ try crypto_test.buffer_of(&setup, &.{0}), text(rt, "prime256v1"), undefined_value, undefined_value, text(rt, "x") }), "TypeError", "ERR_CRYPTO_ECDH_INVALID_FORMAT", "Invalid ECDH format: x");
}

test "ECDH is node's function: its shape, its prototype and its handle" {
    var setup: Setup = undefined;
    try setup.init();
    defer setup.deinit();
    const rt = setup.rt;
    const crypto = setup.crypto;
    const object = @import("../object.zig");
    const constructor = try property(rt, crypto, "ECDH");
    try crypto_test.expect_number(try property(rt, constructor, "length"), 1);
    try crypto_test.expect_number(try property(rt, try property(rt, constructor, "convertKey"), "length"), 5);
    try crypto_test.expect_number(try property(rt, try property(rt, crypto, "createECDH"), "length"), 1);
    const prototype = try property(rt, constructor, "prototype");
    const dh_prototype = try property(rt, try property(rt, crypto, "DiffieHellman"), "prototype");
    for ([_][]const u8{ "computeSecret", "setPrivateKey", "getPrivateKey" }) |name| {
        try testing.expectEqual(try property(rt, dh_prototype, name), try property(rt, prototype, name));
    }
    try testing.expectEqual(undefined_value, try property(rt, prototype, "setPublicKey"));
    const object_constructor = try node_shared.read_global(rt, "Object");
    const names = try method(rt, object_constructor, "getOwnPropertyNames", &.{prototype});
    const joined = try method(rt, names, "join", &.{text(rt, ",")});
    try crypto_test.expect_text(rt, joined, "constructor,computeSecret,setPrivateKey,getPrivateKey,generateKeys,getPublicKey");
    // Called without new, ECDH makes an instance; called on an ECDH, it sets that one's handle.
    const plain = crypto_test.outcome_of_call(rt, constructor, undefined_value, &.{text(rt, "prime256v1")});
    try testing.expect(plain == .value and value_module.is_object(plain.value));
    const blank = try method(rt, object_constructor, "create", &.{prototype});
    const result = crypto_test.outcome_of_call(rt, constructor, blank, &.{text(rt, "prime256v1")});
    try testing.expect(result == .value and result.value == undefined_value);
    const symbols = try method(rt, object_constructor, "getOwnPropertySymbols", &.{blank});
    try crypto_test.expect_number(try property(rt, symbols, "length"), 1);
    // The handle's methods check their receiver.
    const key = try property(rt, symbols, "0");
    const handle = try object.get_property(rt, blank, key);
    const handle_prototype = try object.get_prototype_of(rt, handle);
    for ([_][]const u8{ "generateKeys", "computeSecret", "getPublicKey", "getPrivateKey", "setPrivateKey" }) |name| {
        const handle_method = try property(rt, handle_prototype, name);
        try expect_error(rt, crypto_test.outcome_of_call(rt, handle_method, object.create_plain_object(rt), &.{}), "TypeError", null, "Illegal invocation");
    }
    try testing.expectEqual(undefined_value, try property(rt, handle_prototype, "setPublicKey"));
    const binding = try property(rt, handle_prototype, "constructor");
    try expect_error(rt, crypto_test.outcome_of_call(rt, binding, undefined_value, &.{text(rt, "prime256v1")}), "TypeError", null, null);
    // The DiffieHellmanGroup constructor, called on one of its own, sets that one's handle too.
    const group_constructor = try property(rt, crypto, "DiffieHellmanGroup");
    const group_blank = try method(rt, object_constructor, "create", &.{try property(rt, group_constructor, "prototype")});
    const group_result = crypto_test.outcome_of_call(rt, group_constructor, group_blank, &.{text(rt, "modp14")});
    try testing.expect(group_result == .value and group_result.value == undefined_value);
    try crypto_test.expect_number(try property(rt, group_blank, "verifyError"), 0);
}
