//
// Tests node-crypto-ec.zig: the limb helpers, both fields, points, the encodings EC_POINT_oct2point
// takes and refuses, and scalar multiplication on every curve against keys, encodings and secrets
// node v26 gave (the vectors at the end of this file, made by node's createECDH, generateKeys,
// getPublicKey in each form and computeSecret).
//

const std = @import("std");
const ec = @import("node-crypto-ec.zig");
const curves = @import("node-crypto-ec-curves.zig");

const testing = std.testing;
const Limbs = ec.Limbs;

//
// Returns the bytes of hexadecimal `digits`, in `buffer`.
//
fn hex(buffer: []u8, digits: []const u8) []u8 {
    const bytes = std.fmt.hexToBytes(buffer, digits) catch unreachable;
    return bytes;
}

//
// Returns the group of the curve named `name`.
//
fn group_of(name: []const u8) ec.Group {
    return ec.init(ec.find_curve(name).?);
}

//
// Returns the number hexadecimal `digits` give.
//
fn number(digits: []const u8) Limbs {
    var buffer: [ec.max_limbs * 8]u8 = undefined;
    return ec.from_bytes(hex(&buffer, digits));
}

test "limbs read and write big-endian bytes and count their bits" {
    const value = ec.from_bytes(&[_]u8{ 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08, 0x09 });
    try testing.expectEqual(@as(u64, 0x0203040506070809), value[0]);
    try testing.expectEqual(@as(u64, 1), value[1]);
    try testing.expectEqual(@as(usize, 65), ec.bit_length(value));
    try testing.expectEqual(@as(usize, 0), ec.bit_length(ec.zero));
    var out: [10]u8 = undefined;
    ec.to_bytes(value, &out);
    try testing.expectEqualSlices(u8, &[_]u8{ 0, 1, 2, 3, 4, 5, 6, 7, 8, 9 }, &out);
    try testing.expectEqual(@as(u1, 1), ec.test_bit(value, 64));
    try testing.expectEqual(@as(u1, 0), ec.test_bit(value, 63));
}

test "limbs compare, add, subtract, select, swap and shift" {
    const one = ec.unit;
    const two = ec.from_bytes(&[_]u8{2});
    try testing.expectEqual(std.math.Order.lt, ec.compare(one, two));
    try testing.expectEqual(std.math.Order.gt, ec.compare(two, one));
    try testing.expectEqual(std.math.Order.eq, ec.compare(two, two));
    try testing.expect(ec.is_zero(ec.zero));
    try testing.expect(!ec.is_zero(one));
    try testing.expect(ec.equal(two, two));
    try testing.expect(!ec.equal(one, two));
    var all = ec.zero;
    all[0] = ~@as(u64, 0);
    const sum, const carry = ec.add_limbs(all, one, 1);
    try testing.expectEqual(@as(u64, 0), sum[0]);
    try testing.expectEqual(@as(u64, 1), carry);
    const wide, const no_carry = ec.add_limbs(all, one, 2);
    try testing.expectEqual(@as(u64, 1), wide[1]);
    try testing.expectEqual(@as(u64, 0), no_carry);
    const difference, const borrow = ec.sub_limbs(one, two, 2);
    try testing.expectEqual(~@as(u64, 0), difference[0]);
    try testing.expectEqual(~@as(u64, 0), difference[1]);
    try testing.expectEqual(@as(u64, 1), borrow);
    try testing.expect(ec.equal(ec.select(ec.mask_of(1), one, two), one));
    try testing.expect(ec.equal(ec.select(ec.mask_of(0), one, two), two));
    var left = one;
    var right = two;
    ec.swap(ec.mask_of(0), &left, &right);
    try testing.expect(ec.equal(left, one));
    ec.swap(ec.mask_of(1), &left, &right);
    try testing.expect(ec.equal(left, two) and ec.equal(right, one));
    try testing.expect(ec.equal(ec.shift_right(wide, 0), wide));
    const shifted = ec.shift_right(wide, 1);
    try testing.expectEqual(@as(u64, 1) << 63, shifted[0]);
    try testing.expectEqual(@as(u64, 0), shifted[1]);
}

test "the prime field adds, subtracts, multiplies, inverts and takes square roots" {
    const group = group_of("prime256v1");
    try testing.expectEqual(@as(usize, 4), group.limbs);
    try testing.expectEqual(@as(usize, 256), group.degree);
    try testing.expectEqual(@as(usize, 32), group.field_len);
    const three = ec.fp_to(&group, ec.from_bytes(&[_]u8{3}));
    const five = ec.fp_to(&group, ec.from_bytes(&[_]u8{5}));
    try testing.expect(ec.equal(ec.fp_from(&group, ec.fp_add(&group, three, five)), ec.from_bytes(&[_]u8{8})));
    try testing.expect(ec.equal(ec.fp_from(&group, ec.fp_mul(&group, three, five)), ec.from_bytes(&[_]u8{15})));
    const minus_two = ec.fp_from(&group, ec.fp_sub(&group, three, five));
    const p_minus_two, _ = ec.sub_limbs(group.p, ec.from_bytes(&[_]u8{2}), 4);
    try testing.expect(ec.equal(minus_two, p_minus_two));
    try testing.expect(ec.equal(ec.fp_from(&group, group.one), ec.unit));
    const inverse = ec.fp_inv(&group, three);
    try testing.expect(ec.equal(ec.fp_mul(&group, inverse, three), group.one));
    const nine = ec.fp_sqr(&group, three);
    const root = ec.fp_sqrt(&group, nine).?;
    try testing.expect(ec.equal(ec.fp_sqr(&group, root), nine));
    try testing.expect(ec.equal(ec.fp_sqrt(&group, ec.zero).?, ec.zero));
    // -1 is not a square modulo a prime that is 3 modulo 4.
    try testing.expectEqual(@as(?Limbs, null), ec.fp_sqrt(&group, ec.fp_sub(&group, ec.zero, group.one)));
    try testing.expect(ec.equal(ec.fp_pow(&group, three, ec.from_bytes(&[_]u8{2})), nine));
}

test "Tonelli and Shanks find square roots modulo a prime that is 1 modulo 4" {
    const group = group_of("secp224r1");
    try testing.expectEqual(@as(u64, 1), group.p[0] & 3);
    var found: usize = 0;
    var refused: usize = 0;
    for (2..40) |value| {
        const element = ec.fp_to(&group, ec.from_bytes(&[_]u8{@intCast(value)}));
        if (ec.fp_sqrt(&group, element)) |root| {
            try testing.expect(ec.equal(ec.fp_sqr(&group, root), element));
            found += 1;
        } else {
            refused += 1;
        }
        const square = ec.fp_sqr(&group, element);
        try testing.expect(ec.equal(ec.fp_sqr(&group, ec.fp_sqrt(&group, square).?), square));
    }
    try testing.expect(found > 0 and refused > 0);
}

test "spreading bits squares a word as a binary polynomial" {
    try testing.expectEqual(@as(u64, 0), ec.spread_bits(0));
    try testing.expectEqual(@as(u64, 0x5555555555555555), ec.spread_bits(0xffffffff));
    try testing.expectEqual(@as(u64, 0b1000101), ec.spread_bits(0b1011));
}

test "every binary curve's polynomial has the terms OpenSSL reduces by" {
    for (&curves.curves) |*curve| {
        if (curve.field != .binary) continue;
        const group = ec.init(curve);
        try testing.expect(group.term_count == 3 or group.term_count == 5);
        try testing.expectEqual(group.degree, group.terms[0]);
        try testing.expectEqual(@as(usize, 0), group.terms[group.term_count - 1]);
        // Squaring by spreading bits agrees with multiplying.
        try testing.expect(ec.equal(ec.f2_sqr(&group, group.gx), ec.f2_mul(&group, group.gx, group.gx)));
    }
}

test "the binary field multiplies, inverts, takes square roots and solves quadratics" {
    const group = group_of("sect163k1");
    try testing.expectEqual(@as(usize, 163), group.degree);
    try testing.expectEqual(@as(usize, 3), group.limbs);
    try testing.expectEqual(@as(usize, 21), group.field_len);
    const x = group.gx;
    const inverse = ec.f2_inv(&group, x);
    try testing.expect(ec.equal(ec.f2_mul(&group, x, inverse), ec.unit));
    const root = ec.f2_sqrt(&group, x);
    try testing.expect(ec.equal(ec.f2_sqr(&group, root), x));
    try testing.expect(ec.equal(ec.f2_add(x, x), ec.zero));
    // t^162 * t = t^163, which the polynomial t^163 + t^7 + t^6 + t^3 + 1 reduces.
    var high = ec.zero;
    high[2] = @as(u64, 1) << 34;
    const reduced = ec.f2_mul(&group, high, ec.from_bytes(&[_]u8{2}));
    try testing.expect(ec.equal(reduced, ec.from_bytes(&[_]u8{ 0, 0xc9 })));
    const beta = ec.f2_add(ec.f2_sqr(&group, x), x);
    const z = ec.f2_solve_quad(&group, beta).?;
    try testing.expect(ec.equal(ec.f2_add(ec.f2_sqr(&group, z), z), beta));
    try testing.expect(ec.equal(ec.f2_solve_quad(&group, ec.zero).?, ec.zero));
    // z^2 + z = 1 has no solution when the degree is odd, since the trace of 1 is then 1.
    try testing.expectEqual(@as(?Limbs, null), ec.f2_solve_quad(&group, ec.unit));
}

test "the binary field solves quadratics when its degree is even" {
    const group = group_of("c2pnb176v1");
    try testing.expectEqual(@as(usize, 176), group.degree);
    const z = ec.f2_solve_quad(&group, ec.unit).?;
    try testing.expect(ec.equal(ec.f2_add(ec.f2_sqr(&group, z), z), ec.unit));
}

test "the base point of every curve is on it and has order n" {
    for (&curves.curves) |*curve| {
        const group = ec.init(curve);
        const base = ec.generator(&group);
        try testing.expect(ec.is_on_curve(&group, base));
        try testing.expect(ec.multiply(&group, group.n, base).infinity);
        try testing.expect(ec.check_public(&group, base));
    }
}

test "points off the curve, at infinity or of the wrong order fail the public key check" {
    const group = group_of("prime256v1");
    var off = ec.generator(&group);
    off.y = ec.fp_add(&group, off.y, group.one);
    try testing.expect(!ec.is_on_curve(&group, off));
    try testing.expect(!ec.check_public(&group, off));
    try testing.expect(!ec.check_public(&group, .{ .infinity = true }));
    try testing.expect(ec.is_on_curve(&group, .{ .infinity = true }));
    const binary = group_of("sect163k1");
    // (0, 1) is on sect163k1, with order 2, not n.
    const small: ec.Point = .{ .x = ec.zero, .y = ec.unit };
    try testing.expect(ec.is_on_curve(&binary, small));
    try testing.expect(!ec.check_public(&binary, small));
    try testing.expect(ec.multiply(&binary, ec.from_bytes(&[_]u8{2}), small).infinity);
    try testing.expect(ec.equal(ec.multiply(&binary, ec.from_bytes(&[_]u8{3}), small).y, ec.unit));
    try testing.expect(ec.multiply(&binary, ec.zero, small).infinity);
}

test "scalar multiplication adds, doubles and meets infinity" {
    for ([_][]const u8{ "prime256v1", "sect163k1" }) |name| {
        const group = group_of(name);
        const base = ec.generator(&group);
        try testing.expect(ec.multiply(&group, ec.zero, base).infinity);
        try testing.expect(ec.multiply(&group, ec.unit, .{ .infinity = true }).infinity);
        const one = ec.multiply(&group, ec.unit, base);
        try testing.expect(ec.equal(one.x, base.x) and ec.equal(one.y, base.y));
        const n_minus_one, _ = ec.sub_limbs(group.n, ec.unit, ec.max_limbs);
        const negative = ec.multiply_secret(&group, n_minus_one, base);
        try testing.expect(ec.equal(negative.x, base.x));
        try testing.expect(!ec.equal(negative.y, base.y));
        const n_minus_two, _ = ec.sub_limbs(n_minus_one, ec.unit, ec.max_limbs);
        const doubled = ec.multiply(&group, ec.from_bytes(&[_]u8{2}), base);
        const minus_two = ec.multiply_secret(&group, n_minus_two, base);
        try testing.expect(ec.equal(minus_two.x, doubled.x));
        const secret_one = ec.multiply_secret(&group, ec.unit, base);
        try testing.expect(ec.equal(secret_one.x, base.x) and ec.equal(secret_one.y, base.y));
    }
}

test "Jacobian addition handles infinity, doubling and opposite points" {
    const group = group_of("prime256v1");
    const infinity: ec.Jacobian = .{ .x = group.one, .y = group.one, .z = ec.zero };
    const base: ec.Jacobian = .{ .x = group.gx, .y = group.gy, .z = group.one };
    try testing.expect(ec.equal(ec.jacobian_add(&group, infinity, base).x, base.x));
    try testing.expect(ec.equal(ec.jacobian_add(&group, base, infinity).x, base.x));
    const opposite: ec.Jacobian = .{ .x = group.gx, .y = ec.fp_sub(&group, ec.zero, group.gy), .z = group.one };
    try testing.expect(ec.is_zero(ec.jacobian_add(&group, base, opposite).z));
    const doubled = ec.jacobian_add(&group, base, base);
    const expected = ec.jacobian_double(&group, base);
    try testing.expect(ec.equal(doubled.z, expected.z));
    try testing.expect(ec.is_zero(ec.jacobian_double(&group, infinity).z));
}

test "private keys are checked against n and drawn in range" {
    const group = group_of("secp112r1");
    try testing.expect(!ec.is_private_key(&group, ec.zero));
    try testing.expect(ec.is_private_key(&group, ec.unit));
    try testing.expect(!ec.is_private_key(&group, group.n));
    const Source = struct {
        var counter: u8 = 0;
        fn fill(buffer: []u8) void {
            // The first draw is all ones, above n, so the second is taken.
            for (buffer) |*byte| byte.* = if (counter == 0) 0xff else 0x11;
            counter += 1;
        }
    };
    const key = ec.random_private_key(&group, Source.fill);
    try testing.expect(ec.is_private_key(&group, key));
    try testing.expectEqual(@as(u8, 2), Source.counter);
    const sm2 = group_of("SM2");
    const sm2_key = ec.random_private_key(&sm2, Source.fill);
    try testing.expect(ec.is_private_key(&sm2, sm2_key));
}

test "decode refuses what EC_POINT_oct2point refuses" {
    const group = group_of("prime256v1");
    var buffer: [200]u8 = undefined;
    const bad = [_][]const u8{
        "", "01", "05", "08", "0000", "04", "02", "0400",
        // x = p.
        "02ffffffff00000001000000000000000000000000ffffffffffffffffffffffff",
        // x = 1 gives x^3 - 3x + b, which has no square root on this curve.
        "020000000000000000000000000000000000000000000000000000000000000001",
    };
    for (bad) |digits| {
        try testing.expectError(error.InvalidPoint, ec.decode(&group, hex(&buffer, digits)));
    }
    try testing.expect((try ec.decode(&group, &[_]u8{0})).infinity);
    var encoded: [65]u8 = undefined;
    const base = ec.generator(&group);
    ec.encode(&group, base, .uncompressed, &encoded);
    var wrong_y = encoded;
    wrong_y[64] ^= 1;
    try testing.expectError(error.InvalidPoint, ec.decode(&group, &wrong_y));
    var big_y = encoded;
    @memset(big_y[33..], 0xff);
    try testing.expectError(error.InvalidPoint, ec.decode(&group, &big_y));
    var hybrid: [65]u8 = undefined;
    ec.encode(&group, base, .hybrid, &hybrid);
    hybrid[0] ^= 1;
    try testing.expectError(error.InvalidPoint, ec.decode(&group, &hybrid));
}

test "binary decode takes x = 0 and refuses wide coordinates and bad hybrid bits" {
    const group = group_of("sect163k1");
    var buffer: [100]u8 = undefined;
    const zero_x = "02" ++ "00" ** 21;
    const point = try ec.decode(&group, hex(&buffer, zero_x));
    try testing.expect(ec.equal(point.y, ec.unit));
    const odd = try ec.decode(&group, hex(&buffer, "03" ++ "00" ** 21));
    try testing.expect(ec.equal(odd.y, ec.unit));
    var out: [43]u8 = undefined;
    ec.encode(&group, point, .hybrid, &out);
    try testing.expectEqual(@as(u8, 6), out[0]);
    var compressed: [22]u8 = undefined;
    ec.encode(&group, point, .compressed, &compressed);
    try testing.expectEqual(@as(u8, 2), compressed[0]);
    try testing.expectError(error.InvalidPoint, ec.decode(&group, hex(&buffer, "07" ++ "00" ** 20 ++ "00" ** 20 ++ "0001")));
    try testing.expectError(error.InvalidPoint, ec.decode(&group, hex(&buffer, "02ff" ++ "00" ** 20)));
    try testing.expectError(error.InvalidPoint, ec.decode(&group, hex(&buffer, "04" ++ "00" ** 21 ++ "ff" ++ "00" ** 20)));
    // x = 1 gives z^2 + z = 1 + 1 + 1 = 1, which has no solution on a field of odd degree.
    try testing.expectError(error.InvalidPoint, ec.decode(&group, hex(&buffer, "02" ++ "00" ** 20 ++ "01")));
    var base: [43]u8 = undefined;
    ec.encode(&group, ec.generator(&group), .hybrid, &base);
    base[0] ^= 1;
    try testing.expectError(error.InvalidPoint, ec.decode(&group, &base));
    base[0] ^= 1;
    base[42] ^= 1;
    try testing.expectError(error.InvalidPoint, ec.decode(&group, &base));
}

test "the point at infinity encodes as a single 0" {
    const group = group_of("secp256k1");
    var out: [1]u8 = undefined;
    try testing.expectEqual(@as(usize, 1), ec.encoded_length(&group, .{ .infinity = true }, .compressed));
    ec.encode(&group, .{ .infinity = true }, .hybrid, &out);
    try testing.expectEqual(@as(u8, 0), out[0]);
}

test "curve names are found as OBJ_sn2nid finds them" {
    try testing.expect(ec.find_curve("prime256v1") != null);
    try testing.expect(ec.find_curve("P-256") == null);
    try testing.expect(ec.is_object_name("SHA256"));
    try testing.expect(ec.is_object_name("prime256v1"));
    try testing.expect(ec.is_object_name("X25519"));
    try testing.expect(!ec.is_object_name("sha256"));
    try testing.expect(!ec.is_object_name("nope"));
    try testing.expect(!ec.is_object_name(""));
}

test "every curve gives node's keys, encodings and secrets" {
    for (vectors) |vector| {
        const curve = ec.find_curve(vector.name).?;
        const group = ec.init(curve);
        var buffer: [200]u8 = undefined;
        const private_a = number(vector.private_a);
        const public_a = ec.multiply_secret(&group, private_a, ec.generator(&group));
        inline for (.{ .{ "public_a", ec.Form.uncompressed }, .{ "compressed_a", ec.Form.compressed }, .{ "hybrid_a", ec.Form.hybrid } }) |entry| {
            const expected = hex(&buffer, @field(vector, entry[0]));
            var out: [200]u8 = undefined;
            const length = ec.encoded_length(&group, public_a, entry[1]);
            try testing.expectEqual(expected.len, length);
            ec.encode(&group, public_a, entry[1], out[0..length]);
            try testing.expectEqualSlices(u8, expected, out[0..length]);
            const decoded = try ec.decode(&group, expected);
            try testing.expect(ec.equal(decoded.x, public_a.x) and ec.equal(decoded.y, public_a.y));
        }
        const public_b = try ec.decode(&group, hex(&buffer, vector.public_b));
        try testing.expect(ec.check_public(&group, public_b));
        if (std.mem.startsWith(u8, vector.secret, "ERR:")) {
            continue;
        }
        const shared = ec.multiply_secret(&group, private_a, public_b);
        var secret: [100]u8 = undefined;
        var x = shared.x;
        if (curve.field == .prime) x = ec.fp_from(&group, x);
        ec.to_bytes(x, secret[0..group.field_len]);
        try testing.expectEqualSlices(u8, hex(&buffer, vector.secret), secret[0..group.field_len]);
    }
}

//
// One curve's keys from node: a private key, its public key in each form, a second public key,
// and the secret the first computes with the second's public key, or the error node gave.
//
const Vector = struct {
    name: []const u8,
    private_a: []const u8,
    public_a: []const u8,
    compressed_a: []const u8,
    hybrid_a: []const u8,
    public_b: []const u8,
    secret: []const u8,
};

//
// node v26's keys for every curve getCurves lists.
//
const vectors = [_]Vector{
    .{ .name = "Oakley-EC2N-3", .private_a = "0164cb96c614228fe5fba80b6a6050a53d09d534", .public_a = "0400c8f8320fbdbde99c7d300075639aac20b9b37e04d6181edb4e5d11986471db77229b372891f006", .compressed_a = "0300c8f8320fbdbde99c7d300075639aac20b9b37e", .hybrid_a = "0700c8f8320fbdbde99c7d300075639aac20b9b37e04d6181edb4e5d11986471db77229b372891f006", .public_b = "0401be6111739180882bfc5ced0aacc4c6c88c1a1306af136b18d3c12820c32da2c8decfc757905054", .secret = "035a8af9d279b0895f761dc6659ccfc708b8b7c6" },
    .{ .name = "Oakley-EC2N-4", .private_a = "9b1edfafc6dbb48e4d766fe137c32ab040766c3039467e", .public_a = "04005222a1bddbfeed6ccc0db2297a373de34f4cb7ad27ab0800f919d9c7ba1d3c1cf004a9d53ae575e24a4feaed96af25", .compressed_a = "03005222a1bddbfeed6ccc0db2297a373de34f4cb7ad27ab08", .hybrid_a = "07005222a1bddbfeed6ccc0db2297a373de34f4cb7ad27ab0800f919d9c7ba1d3c1cf004a9d53ae575e24a4feaed96af25", .public_b = "0401e5e03a840439bfd8ab3805d20a45658204b1939ad5b9de007a6c912d4d7f30631257eb5281f4ecd5170ee96c23d62e", .secret = "017c3900166b17316ded8ff3603737b285b842fc8a3229a0" },
    .{ .name = "SM2", .private_a = "38fe7b2c5945c5f1395d53ada325ac45f8e6d1ac89b07748da669129e1702954", .public_a = "04cd0b52efd9553339c7cb0b17c41f873af07a2cce6718ab03d57d2fa906fe63dc58b50764e88ab0f4d56e2aebbf63d32db648ff642bdceae964dc1c1a54e0ef9c", .compressed_a = "02cd0b52efd9553339c7cb0b17c41f873af07a2cce6718ab03d57d2fa906fe63dc", .hybrid_a = "06cd0b52efd9553339c7cb0b17c41f873af07a2cce6718ab03d57d2fa906fe63dc58b50764e88ab0f4d56e2aebbf63d32db648ff642bdceae964dc1c1a54e0ef9c", .public_b = "0451756846309ea4e066823e844db133d37eb80e40d6352f9b98e55a81e10f0cea67003c8f8274bf8b22191554eb6a9ea8b5c21c547759e6fa272b12ca7dffaaf4", .secret = "ERR:ERR_CRYPTO_OPERATION_FAILED" },
    .{ .name = "brainpoolP160r1", .private_a = "ddcbf33a80a18ec080e5526436cf26e0aa0a4911", .public_a = "043d1e6d4177bb8c7f317ca58a2374fbb822f880d2e78c85a7004d47fde026469ec5c949d984d93b58", .compressed_a = "023d1e6d4177bb8c7f317ca58a2374fbb822f880d2", .hybrid_a = "063d1e6d4177bb8c7f317ca58a2374fbb822f880d2e78c85a7004d47fde026469ec5c949d984d93b58", .public_b = "043051842d5c50af226dfbe732b4f7cc588a18c5f47e7c3182796347d6fc5b7e8b1ca058fa181fd3a8", .secret = "35da0534d6dc225c0ef3417796bf631ce6cd421a" },
    .{ .name = "brainpoolP160t1", .private_a = "ced13f54555415923cb4645b3caaaa8f2c09c4ea", .public_a = "04e7f465127c093b011deb261f88899944b89034fd93d1bf41c319bfb5f512062baeeab84749fcb6a7", .compressed_a = "03e7f465127c093b011deb261f88899944b89034fd", .hybrid_a = "07e7f465127c093b011deb261f88899944b89034fd93d1bf41c319bfb5f512062baeeab84749fcb6a7", .public_b = "04435f33346322e80e7252fd4ea9807732bb6fdfe262f405f7973a7ad28a85f791c32a59110d0bfdf0", .secret = "de144fcd2ebd0eeacacc3da447d51cbc9603bdb8" },
    .{ .name = "brainpoolP192r1", .private_a = "941b4e7e6a1909634fbc19f52c38c76449f94b0739ad1f12", .public_a = "044c1b3f5f3d7aa67e6ad2af66aa0fe78200e109938fcdb62f41307d2888f010977c7a6d48ac26e58ec0b537f799cac9d6", .compressed_a = "024c1b3f5f3d7aa67e6ad2af66aa0fe78200e109938fcdb62f", .hybrid_a = "064c1b3f5f3d7aa67e6ad2af66aa0fe78200e109938fcdb62f41307d2888f010977c7a6d48ac26e58ec0b537f799cac9d6", .public_b = "041e6da58f61ffad929c51fefb28fe43be85fba55e570805eb40b03c43bb858365a89fe37e4e7e981115e6542cee82ae7f", .secret = "789797cd0ea1704601ab0be0fffcd13f4d3ccfcfd2be9d8c" },
    .{ .name = "brainpoolP192t1", .private_a = "11d5ff2ee84f4b06be792763b332c734f32813f5776fd11c", .public_a = "0499c86f022a4eb4d2437f57ce977487876c42c66ef6508cf369b3bb6f8680dea6afb0095f21bb607618c0dc39047c72eb", .compressed_a = "0399c86f022a4eb4d2437f57ce977487876c42c66ef6508cf3", .hybrid_a = "0799c86f022a4eb4d2437f57ce977487876c42c66ef6508cf369b3bb6f8680dea6afb0095f21bb607618c0dc39047c72eb", .public_b = "042036b8c833625b6f8de664d30115d4e2b0594d9ad2ebad8b1f5b6dc7bd02ccf7a337f299ec1713bb768f9be2fb65f1e1", .secret = "17a5872f4d5e3d5d40213c332582ef6e680107b1321d0377" },
    .{ .name = "brainpoolP224r1", .private_a = "23e7f9d39c4ac509e3e78797839fd24b895aceeb7c8b3bb25ef6cc36", .public_a = "046d0436fd9e2f05d7f5cd306b6944cc91b955cd8cce46811621ea282c749a9fd5fe87ee97ba4f5ddfb03ee875a6d6d79e80a5bc13ad550f5f", .compressed_a = "036d0436fd9e2f05d7f5cd306b6944cc91b955cd8cce46811621ea282c", .hybrid_a = "076d0436fd9e2f05d7f5cd306b6944cc91b955cd8cce46811621ea282c749a9fd5fe87ee97ba4f5ddfb03ee875a6d6d79e80a5bc13ad550f5f", .public_b = "040eeccdc7bccfe3088bbefc82f6c3974bd4ec796187b0d1a537ad3a0fcbf940e4284b9ff8eae9146214c188774bd8b3cff75b605589dfaf4e", .secret = "09c1fc45fc82c7e32b6c651deb0c5bf978c5b7382a28fe0bc54ae0ba" },
    .{ .name = "brainpoolP224t1", .private_a = "13eab3b44a5fc81052316e4f630bafafa2ec2cf62e13df0e6ef16a5e", .public_a = "04669bd984f53a93fb766d9b416aa304d08eb063a6fa0078f3809699cf7cbe76e1ae6ed584cca78d60ef3a684a6867d722f0fa0fc1aa382fee", .compressed_a = "02669bd984f53a93fb766d9b416aa304d08eb063a6fa0078f3809699cf", .hybrid_a = "06669bd984f53a93fb766d9b416aa304d08eb063a6fa0078f3809699cf7cbe76e1ae6ed584cca78d60ef3a684a6867d722f0fa0fc1aa382fee", .public_b = "0499fa1322aa873539125ceac422616619ee32bf44428a4b82be263a8a2c296576caeb79db1377d0921931d3dce48cff0dbfbae64898718551", .secret = "c8a3c221e90b576eecba1384e29af81fccd2096e2089acfac97e58fe" },
    .{ .name = "brainpoolP256r1", .private_a = "a9974bf165de5e4dafa99c3cc3b7059689172b1bc4f2968c0645b5634df20276", .public_a = "0401399b00f6b628b5db38bdc992ab1c381d28289692e7f868ede5f21da272056e3df659ce58c01771fbb1c280e3cefc313d334dd89645280d49c486dbc682044f", .compressed_a = "0301399b00f6b628b5db38bdc992ab1c381d28289692e7f868ede5f21da272056e", .hybrid_a = "0701399b00f6b628b5db38bdc992ab1c381d28289692e7f868ede5f21da272056e3df659ce58c01771fbb1c280e3cefc313d334dd89645280d49c486dbc682044f", .public_b = "043123452ad36f6d93eabebaeff6496c075d153933891ecf232e3638865bb07d3d4a55f017788074044d70a9b4b7c985bed632c621a1bd841d939902cf7125d9ae", .secret = "5bc87d45693dbd2da6ab40071ec155b4a9fad9f184d95957b7d285528a0d973d" },
    .{ .name = "brainpoolP256t1", .private_a = "5aeb59b7087dc5dd74a20dad6f03b4ed2c00f88ba96a08edbb43af34680ac372", .public_a = "0414876104d8bf66d9243d5ab6ab81b02019308ef306b57bf94bd3bdb4053b15319ef43e4dff7783b3c6accadc880403662703395cb066630df56c7f981832dd7b", .compressed_a = "0314876104d8bf66d9243d5ab6ab81b02019308ef306b57bf94bd3bdb4053b1531", .hybrid_a = "0714876104d8bf66d9243d5ab6ab81b02019308ef306b57bf94bd3bdb4053b15319ef43e4dff7783b3c6accadc880403662703395cb066630df56c7f981832dd7b", .public_b = "042e130144b7837ffe9e66b18f4f53ac3300b413e9396aa556133177934b5c39d5332dd05f2dd7ae0553092dfe2b5d74681306997cb4073d7d7c5a060caf71e57b", .secret = "420b342e58b3d8cd17790ada4abc9c6e1fe6674a29a6f7e7fe858d460c0afa37" },
    .{ .name = "brainpoolP320r1", .private_a = "04cb4556590fd0d97d1a3d98f8b269d649bbe338e78540ba7a5bfbfd230023552aff3f1c71040977", .public_a = "04624889cae1053a339e5d35a9b21fbd98be27072bf2d84afc7262e297915676357b3bf3bd4a2eae8821d8d1bf2c55e9b78d078543db2f62d9a74453653970a0a6331f5b02eaa357c6902a3ba6b383ff39", .compressed_a = "03624889cae1053a339e5d35a9b21fbd98be27072bf2d84afc7262e297915676357b3bf3bd4a2eae88", .hybrid_a = "07624889cae1053a339e5d35a9b21fbd98be27072bf2d84afc7262e297915676357b3bf3bd4a2eae8821d8d1bf2c55e9b78d078543db2f62d9a74453653970a0a6331f5b02eaa357c6902a3ba6b383ff39", .public_b = "047a5a46f2a28a217aca4dfb835860752c7e1456498061a5ea9e8e58835a88599a280d25bd2c3858d51e1c8b54c3bbe7af454f0d728da04b2128723d8816d560a9ee083d135248ff5b1ece9712bb7e0727", .secret = "8ca3b19cd8115c3917aa0e1691703d3ac4643a441fa2f4cd5fded23cab70e6cf33ee96a418170f30" },
    .{ .name = "brainpoolP320t1", .private_a = "70aa185d914c288c005dafd82cec2ca20e769c83f27cbeebecb09fbee42b666b0619c4c0d71a9a36", .public_a = "04c8c9d204dc05cc2421a420d24576bc1432c7ba43eb6dc5ebef7990cc422a156c2d47abaa3ad987a0c0581b53c6b0b4ec7c62c0b755cb7b463731edb7d29f0973562abf4b4594a94e7ada16d57acd5073", .compressed_a = "03c8c9d204dc05cc2421a420d24576bc1432c7ba43eb6dc5ebef7990cc422a156c2d47abaa3ad987a0", .hybrid_a = "07c8c9d204dc05cc2421a420d24576bc1432c7ba43eb6dc5ebef7990cc422a156c2d47abaa3ad987a0c0581b53c6b0b4ec7c62c0b755cb7b463731edb7d29f0973562abf4b4594a94e7ada16d57acd5073", .public_b = "04c6bb85e5ba9c45f5d48a0ea17543d5fb12947ca37016396685f02d5c3ff59cb5ae9ae23d381cd088591652941924d2ad3a4354fa4eece7d5f146743c57863e81d8ec82cf4aaa4227bf201e08074aa6d1", .secret = "6882bfb88704e6c66009643fcfe7bedc0674669bed0b9ac2b8bd0e7a779e853136b3f73d529a09dd" },
    .{ .name = "brainpoolP384r1", .private_a = "439fedb14e34b7b6e2958551671a470af5afd6ecd7847bae4db70948e14afacf411dbb0b0aaa121d875f01be61662302", .public_a = "0440d558329880e3e20da65b07fe546ba1dd438ea9c82b99294ad669cfb0c6ee26fdcb63e81c73dc14f4da2d9484abde680a424f97ea9e20b9e01b3813f1bd1c30b44849732c5b23900a71dfb4ffe19243f3ddd4013cf239f7090cfda015ab6a17", .compressed_a = "0340d558329880e3e20da65b07fe546ba1dd438ea9c82b99294ad669cfb0c6ee26fdcb63e81c73dc14f4da2d9484abde68", .hybrid_a = "0740d558329880e3e20da65b07fe546ba1dd438ea9c82b99294ad669cfb0c6ee26fdcb63e81c73dc14f4da2d9484abde680a424f97ea9e20b9e01b3813f1bd1c30b44849732c5b23900a71dfb4ffe19243f3ddd4013cf239f7090cfda015ab6a17", .public_b = "0485977b36880ce10223c2e096e95e18dd76c4d662393195434d51194f9488b1e96a15517e36b3e224766957649984bc2e1f5cec78e8f0c4c6b572cf22783b4649e5f4bf8a3295b9b5519c0d6e87157c45314a53ee58b868e141ab2ce9905bdde8", .secret = "033e9a501d3d5f2b623ee3da1928aa6e9d5f781149dcb06a035d40924fa00aba89a130dc9d6149a926b8301c9e35f437" },
    .{ .name = "brainpoolP384t1", .private_a = "6d1d111670ae2bcd27bd78a666ca34f9ff7a8572e0ed0aa2d29793744d2df99279da42272bc3175d933e22006d547843", .public_a = "040324681b8dc6658fcb51e2f6e2265b09e169b9631324233821dc86afb8602ffc960a67a650fbcf8d130b4d07330081688b66d8b967779f8e9809f6b5ec0f19d25744b542f08afa7765e21106a3df620f5a05e6ddf6e3151e279dbb5d87adacaa", .compressed_a = "020324681b8dc6658fcb51e2f6e2265b09e169b9631324233821dc86afb8602ffc960a67a650fbcf8d130b4d0733008168", .hybrid_a = "060324681b8dc6658fcb51e2f6e2265b09e169b9631324233821dc86afb8602ffc960a67a650fbcf8d130b4d07330081688b66d8b967779f8e9809f6b5ec0f19d25744b542f08afa7765e21106a3df620f5a05e6ddf6e3151e279dbb5d87adacaa", .public_b = "047a57885f3ee729dffe290a7dbfef7f602504babcbf147457a939b38a99dffd711d63723ca29ce404c854d31b10eb248c1a079b68b2e2b957c0d6ae926e3a4f2144b01a7acd89ee9e0f0679eb3f535a64a2c44a91f4ddb792714686e1f26e3639", .secret = "67f2e6c917f226beba9860272f5fdd3f66ec4176f5b8c44517f42e2a9f95f63430ef18579173d8672db8081df9bcc253" },
    .{ .name = "brainpoolP512r1", .private_a = "058199af88217dbcf20e5259b469d62d03d7034346062728a2af992425c4708dd53a412e96b34e45efb93c3b184ce9020e382aaab439ed6ac39d9cca9feab590", .public_a = "04389b46d53fb89ddf942aa3d58f30250b521b2e617d1434cff82d7c302c9ecab21993612404f19e80fddd97f880bcf3fe5addfc9e4fb5d56fa72b5a7b3c6ed0d61a292047e68fbbe38147511842bf9885ac980286845983b5fc302760eb2e2a30f8ea799007db13f3441100b41ccbb30f0a72e4919f4d7648bb5fb56dc6d3ab7b", .compressed_a = "03389b46d53fb89ddf942aa3d58f30250b521b2e617d1434cff82d7c302c9ecab21993612404f19e80fddd97f880bcf3fe5addfc9e4fb5d56fa72b5a7b3c6ed0d6", .hybrid_a = "07389b46d53fb89ddf942aa3d58f30250b521b2e617d1434cff82d7c302c9ecab21993612404f19e80fddd97f880bcf3fe5addfc9e4fb5d56fa72b5a7b3c6ed0d61a292047e68fbbe38147511842bf9885ac980286845983b5fc302760eb2e2a30f8ea799007db13f3441100b41ccbb30f0a72e4919f4d7648bb5fb56dc6d3ab7b", .public_b = "046c546d5b070dfc35585e748db00e354cdacfe94c530486de266e9e230c5f73e01bcdcd09c51a3b59b0a70a45b89a11effb885d9b7b1ce1f9ed2f50ebbebe2fa58dfcdda32b5af73706f399c87c7e8bf9a69f19a84d8f79ed7f0fe9ae1c2c3526c4c7d2e4b35fe79f9331dc2e099e800e074633e5d2ca36f31a0df1b68d2cf82f", .secret = "81a1413a07d2dbed21d272f920004deece536429b9dc9c732c1a18ee0f8d08aa82790e143d74f2dcf8dbc2eeb3acee85ead2dfa972193a876b15380f41b9213d" },
    .{ .name = "brainpoolP512t1", .private_a = "09c1d7d1f16048c3f6f70af33821a0aaa77f73a3c4e3a9a3803c79656dca7197dc11cbcce36620d800de467fc71f47bcf340e746c105ea83dd033e00e9c5b345", .public_a = "0495c4d9658ae9c027c6b9bca3f912b8985ab13f52e9624da31dfd10f282c85884efed88294a647b79b4cac5f887132063d1bc80faa89d52f43fa769784431bfd8203cf5ab002a26bfbcb07c395e76fc5f395f27a495465b62c70149a820bc4630b94477a25e5f11bb1811365e322ebdf5cb26695e66e243ee904a873270957e3d", .compressed_a = "0395c4d9658ae9c027c6b9bca3f912b8985ab13f52e9624da31dfd10f282c85884efed88294a647b79b4cac5f887132063d1bc80faa89d52f43fa769784431bfd8", .hybrid_a = "0795c4d9658ae9c027c6b9bca3f912b8985ab13f52e9624da31dfd10f282c85884efed88294a647b79b4cac5f887132063d1bc80faa89d52f43fa769784431bfd8203cf5ab002a26bfbcb07c395e76fc5f395f27a495465b62c70149a820bc4630b94477a25e5f11bb1811365e322ebdf5cb26695e66e243ee904a873270957e3d", .public_b = "04a704a2d2081b09d29ae54bf82f06ac181a7229445d1a761df8c0e769993bc2ad3a6070ee524a3719d654e8a3fc5f3b674ae8ad573d649bcbfb24bd701d74c9934b2cb77559cc3efeac6a7afed76b0a4f53e3a57fcd6b6549bd091332fa265982076d7c8c91cd46bff118d90a09d6b2ade13ce5c088a727ac0974ddb13af0413f", .secret = "43a340d718aecb0bc704124b1a4b7ca6cf0b2f4a6c19a2ebf42eb41a7ea404bc6698d6f6d51721156dbb92ee504bee2ad6ad7baae787414a060685d0d677ecfd" },
    .{ .name = "c2pnb163v1", .private_a = "f6478c6956345db1aa01b11f0682cfc4d44960ad", .public_a = "04025d3bb932dd7fb0d26af654a551f3e133b72998c5002f6d7578825427fcc2888eecc5876471dbf947b9", .compressed_a = "03025d3bb932dd7fb0d26af654a551f3e133b72998c5", .hybrid_a = "07025d3bb932dd7fb0d26af654a551f3e133b72998c5002f6d7578825427fcc2888eecc5876471dbf947b9", .public_b = "040000c4674eba0f0256c6f7aeac02966ab27afd09cf02028d1f2dbd4f1a4ec4c598cfe38dcb08f557fb72", .secret = "028605a230c2c1fde3ff171d75081d442236303a92" },
    .{ .name = "c2pnb163v2", .private_a = "02019b00fe714c5f19ac4fecf7be1897571656987c", .public_a = "04066c06fbb3775e41094f99b3f5662658e11ca1a3990575fe81da3c91a28d2f18e4cc878b73d43dfdb193", .compressed_a = "03066c06fbb3775e41094f99b3f5662658e11ca1a399", .hybrid_a = "07066c06fbb3775e41094f99b3f5662658e11ca1a3990575fe81da3c91a28d2f18e4cc878b73d43dfdb193", .public_b = "0401e35fae8811715ab035d018ba2bf3c43e614699ad0441b3cc800302061e10b3a38fb95d2c735050d249", .secret = "069e4e3ef7e11d529332761c9c73db91530bdca613" },
    .{ .name = "c2pnb163v3", .private_a = "011cb4c8365384036ae3405ab77de134aa1f87802c", .public_a = "0400cd0a0a0c429283be18696afeba104cf00b0a4d24001e5425366f3f3b55c166e05eb33913a920d4b9cf", .compressed_a = "0300cd0a0a0c429283be18696afeba104cf00b0a4d24", .hybrid_a = "0700cd0a0a0c429283be18696afeba104cf00b0a4d24001e5425366f3f3b55c166e05eb33913a920d4b9cf", .public_b = "040279d01a3226bea7d255c12f73ba4aa524a08bde49024f5cd3cb0c9b552ddea6469eea09061a41436e1d", .secret = "051524b2a3e30728ed52673903b6bcb6b30653f94b" },
    .{ .name = "c2pnb176v1", .private_a = "c25fa7cf0a1b7cd554d0edf61d234942b510fceb", .public_a = "049ed3c61fd30b6dfa2c3a0429f91096add93f68fdb00df7674079ef03902b929f79de301a9a2dea9408cc98f0", .compressed_a = "029ed3c61fd30b6dfa2c3a0429f91096add93f68fdb00d", .hybrid_a = "069ed3c61fd30b6dfa2c3a0429f91096add93f68fdb00df7674079ef03902b929f79de301a9a2dea9408cc98f0", .public_b = "047a3867690d3a3be379b4222aa27e669993d2f25ff7ca4d13415c3c96ed93cea19fe19bab9f3050bc4199ca10", .secret = "185d340df0bb6a12481a588ab29bbcbb367e8ea4e810" },
    .{ .name = "c2pnb208w1", .private_a = "609bfd6211f6bcce8d111377812636c72d1aba8c6eb50e15", .public_a = "04bec1474d5d7381a058d17125a6396dd2e87a134248eee575b27d7e6299b6e1c09c0c9552eea054cd46c7600ecf3b91b7bb152fd1", .compressed_a = "03bec1474d5d7381a058d17125a6396dd2e87a134248eee575b27d", .hybrid_a = "07bec1474d5d7381a058d17125a6396dd2e87a134248eee575b27d7e6299b6e1c09c0c9552eea054cd46c7600ecf3b91b7bb152fd1", .public_b = "04e31b4e9e63e00d780f88644b8987d04dc9156395864a7096412f6475f9b0e76bc48668a8dc58cc72c5ef88b664526350c521e947", .secret = "59dfb8345848f0cc080108ebdbcdb3d3e340a4459b42a3bd1941" },
    .{ .name = "c2pnb272w1", .private_a = "ae37082fcf03f83e00280e36441d9aeaccf15045f91605b4b5a758ee3781b311", .public_a = "049ba60c19501534f8bf47a9cae6aeb062e18ad2216b28861c4c39b95457ca1d427bb79ec0d3368315842de761d1eb1084dc9a98c3727101cab0a11c3d310165b73a8df37a", .compressed_a = "039ba60c19501534f8bf47a9cae6aeb062e18ad2216b28861c4c39b95457ca1d427bb7", .hybrid_a = "079ba60c19501534f8bf47a9cae6aeb062e18ad2216b28861c4c39b95457ca1d427bb79ec0d3368315842de761d1eb1084dc9a98c3727101cab0a11c3d310165b73a8df37a", .public_b = "0427a3c3ff86d45dba09a9dbe3a6437b6653579a8de865f98ab3e8de5f7ac32a909b99667490d69aa8c9287b512f1dc050901cdf89e5175a715d8656eb5c5e0cab35790da9", .secret = "8e6acfe512022714e9c7b310ac11da01cab69655d14c24b275e76b3940f9b9e254bd" },
    .{ .name = "c2pnb304w1", .private_a = "8db20054973f79f1de32e3dc74e50f8f6da0b04791ecf8c78087118b8fa01e57090f71ce", .public_a = "044139e1e676b5ba202e644fb949225028cb1c7fdce21f857ddca53b017c32ef717f5a5eef58cea79456f063cb6242a2e339f2fbbb68b196172ce8b4c19716d29ce0e67c9a4081c59f6b943279", .compressed_a = "024139e1e676b5ba202e644fb949225028cb1c7fdce21f857ddca53b017c32ef717f5a5eef58ce", .hybrid_a = "064139e1e676b5ba202e644fb949225028cb1c7fdce21f857ddca53b017c32ef717f5a5eef58cea79456f063cb6242a2e339f2fbbb68b196172ce8b4c19716d29ce0e67c9a4081c59f6b943279", .public_b = "042d7d8c9061bab731d915de24032d57259b05dd2006d067515b1ec34123e5a3bd11780d99d989ef91227d1c83e54ab89106263ab2cbe2be000ad6f444ae0317698115b149b71fca0671461989", .secret = "2ae8699b204e0b971b346a4122fc910f7c916ab0d015bb0170eb561c273ff55b61adde33235c" },
    .{ .name = "c2pnb368w1", .private_a = "37825ffff74f7c25a1ac14edf4021a4e7c61e8853c2e190a501fe541a73123648b61b34e4a18bdd16d129292", .public_a = "04cbe37f51e906daf44dd83e79fb71e02a5de6e3413bbc35e4d9fdcbd6475b01b5fd9932c7ac535e2f520ebcaccdf86fbe04cb6d70f4695953b1e92446354d58f348956ea94eb9036192ba813008a1448d76fc82dbbad7f1a8f6e9a465", .compressed_a = "03cbe37f51e906daf44dd83e79fb71e02a5de6e3413bbc35e4d9fdcbd6475b01b5fd9932c7ac535e2f520ebcaccdf8", .hybrid_a = "07cbe37f51e906daf44dd83e79fb71e02a5de6e3413bbc35e4d9fdcbd6475b01b5fd9932c7ac535e2f520ebcaccdf86fbe04cb6d70f4695953b1e92446354d58f348956ea94eb9036192ba813008a1448d76fc82dbbad7f1a8f6e9a465", .public_b = "04000372d1d1fe67f904a5a777af5f458e1bf75b23d1918e2c9f36f13d0696f4b90c5846bf302013df776b50a501dd0eb28cfb06cabf3f5aac6167ed0d66c577056fed2134643f0ec4e4e4400b4c41eba95a34dbb761100e4aad560e28", .secret = "e330d46d58123a1af3cbce3f21c6c0ba8dfb52343e347cf1c3240dbcda8135fb83488781b6130c2cf607788709ef" },
    .{ .name = "c2tnb191v1", .private_a = "23a272c1cffe988afbd789395ce4155734d336e4610168dc", .public_a = "04627130dbbdf439daf6e220e7c3af036b12fc84e24785c3e31c96c7d805908a5a89397fd417f0d5006b8cd8277c6cd995", .compressed_a = "02627130dbbdf439daf6e220e7c3af036b12fc84e24785c3e3", .hybrid_a = "06627130dbbdf439daf6e220e7c3af036b12fc84e24785c3e31c96c7d805908a5a89397fd417f0d5006b8cd8277c6cd995", .public_b = "042b19c398a3acbc6dd96c4b2986fe01fa70244e35b715e2ed18a57cc808e63b908dd4b71f2da7ac9ef12663025213a3ba", .secret = "309914009bcaf12e40c37dee8c4a2b3e676a216c96502339" },
    .{ .name = "c2tnb191v2", .private_a = "1a0bb0ea5224411085f7109f0cec4f652988ba5b17696b6c", .public_a = "046e701b41d42aa48118633078240c2aa5636244071786592c559371ffec3400ec041c51fc6b8ee4f45feab16ca11fb355", .compressed_a = "036e701b41d42aa48118633078240c2aa5636244071786592c", .hybrid_a = "076e701b41d42aa48118633078240c2aa5636244071786592c559371ffec3400ec041c51fc6b8ee4f45feab16ca11fb355", .public_b = "0455bc905ee93feaeec4365591ccff08c68ff3379ceb937d3874f3211779e72e707633f192686b9d8db1bd24363f5c8c68", .secret = "47cdc74ad3f12bf5ff9d4fc1070f7c3a12c94ce3e8d8a13e" },
    .{ .name = "c2tnb191v3", .private_a = "12b1a977b37bc84f7761b1dd63d5929a4a2b8a687f766ecb", .public_a = "043c68ab4791999a0bfc0239551fed3853a70884c8a56191e7755a6b75181c24a11e9343f06b27fb216ad58111375e2087", .compressed_a = "023c68ab4791999a0bfc0239551fed3853a70884c8a56191e7", .hybrid_a = "063c68ab4791999a0bfc0239551fed3853a70884c8a56191e7755a6b75181c24a11e9343f06b27fb216ad58111375e2087", .public_b = "0410e20be3e11a1ff7cd49af69df7bff86010986e262fd18e752a2ce8ac2bbbb0609e43b2feb072d0771b144d398c607e0", .secret = "1ee3c8b1e64465fa68ebffecff96cbfb18f00ba06ccb833d" },
    .{ .name = "c2tnb239v1", .private_a = "08f8fd503cb259f5d3e586ed0bd4440409f3fef868fbf8477fd9ba7e303f", .public_a = "04670e7f04b6e0d64858372ed4fff87026f545ca798e431654eed43d34920a40b856377ea63288e6a6739c27dabcae347e2dd40d79b7aa814a4c16b21d", .compressed_a = "03670e7f04b6e0d64858372ed4fff87026f545ca798e431654eed43d34920a", .hybrid_a = "07670e7f04b6e0d64858372ed4fff87026f545ca798e431654eed43d34920a40b856377ea63288e6a6739c27dabcae347e2dd40d79b7aa814a4c16b21d", .public_b = "04470045944b5b20b6efb93116f81213af15573d238a10eeada06eb6f19e1728c456d6faec63599d09e427834b01459b6b96e9869a0ce08f9d563a8a55", .secret = "559f9d17b54813fb9ddb0b21e1d0d11f18daae3c2dab4a9f26d4dde9134c" },
    .{ .name = "c2tnb239v2", .private_a = "1220900e8e1b3916d35e1c2de1d80b2849e9f609766cf485225874fc5eca", .public_a = "046578062b9a4d5c40bb54f1964d9cf6b49d056ff037d8a42f33e0a53baca4200e569519eb9fe03d0e334c3a31d09bc51d6ee29ee9622d4696103d9de9", .compressed_a = "026578062b9a4d5c40bb54f1964d9cf6b49d056ff037d8a42f33e0a53baca4", .hybrid_a = "066578062b9a4d5c40bb54f1964d9cf6b49d056ff037d8a42f33e0a53baca4200e569519eb9fe03d0e334c3a31d09bc51d6ee29ee9622d4696103d9de9", .public_b = "04346ff458438a4baedde36c815a9c1f27543adea63ed8a8f5804e188ea8616e9cbe55c90042aecbe642812a0c44ac6ffd312b1471f17e867f90de28bd", .secret = "3bebee3e99f32c8ed26baafe813047e27059e0aa3ad7074c7f8bb12be844" },
    .{ .name = "c2tnb239v3", .private_a = "094b5928407904119757a15878bbbcade49230fad3127c6b49f13cbfdff8", .public_a = "040e5813f6b842ff2f633c79b6798016a25bc6a1ea6967fb5e6cdb0e4ffbaa28b7fd8123f6f64403c1c26a189341ccdbc558d4d1c9599bf4c431de6a8a", .compressed_a = "030e5813f6b842ff2f633c79b6798016a25bc6a1ea6967fb5e6cdb0e4ffbaa", .hybrid_a = "070e5813f6b842ff2f633c79b6798016a25bc6a1ea6967fb5e6cdb0e4ffbaa28b7fd8123f6f64403c1c26a189341ccdbc558d4d1c9599bf4c431de6a8a", .public_b = "0410ae664e00c96311c068e95736a8c1489b4a4f1765e1757862eb78eb56f1266157d6d973fb25aa6d23bdf385bea9f24a23bbc02fcb33e3425f17e843", .secret = "41a16adedae07d5f38fbd34f304df141e78711bb7f814b43096c1be57a9e" },
    .{ .name = "c2tnb359v1", .private_a = "2191dd03e28858665671058b10f9b2249d598916ec8c816daaceca4a11c42fc430182a04f4a8085d1c660c1f", .public_a = "043ec6253a8bcd759464410b2ebc443043e9776b5a0c814bf7b1af7d011e08dd19c17e797897d4cdd2e8bcb9eeea68ff4a14e2e85e15f919d6e228e4e97fab20ebdaf1f6a3436d32de8efe5dffd004fce41021709c389a29f7e2cf", .compressed_a = "023ec6253a8bcd759464410b2ebc443043e9776b5a0c814bf7b1af7d011e08dd19c17e797897d4cdd2e8bcb9eeea", .hybrid_a = "063ec6253a8bcd759464410b2ebc443043e9776b5a0c814bf7b1af7d011e08dd19c17e797897d4cdd2e8bcb9eeea68ff4a14e2e85e15f919d6e228e4e97fab20ebdaf1f6a3436d32de8efe5dffd004fce41021709c389a29f7e2cf", .public_b = "044b9372c3fcc2150addaec50ca0b8cf0cbd462e5a48c60ed0d2686f87ce870664ad6984a0d0aa5d3f2fca8a3ca545ebfb42da3ff425a4af8f2c01eb871048c6b0fa3fabadf4c26be43c565aa899127cd41d1b56db98e7d3c9c114", .secret = "6e7bf75c92d9b22c02d8e177700273d49e0b5a2462a2de962e91ec14272f3960480b56e1418c5e9f5d3b0e07c0" },
    .{ .name = "c2tnb431r1", .private_a = "0339f40ffd7c5cbc2b6d03287c58ebc488ecc5d5f48b86b7c651213f19347654ddadd66d42bc5c9ed7f4605e2ff075177ecb16d8a2", .public_a = "04348551a2cd0121c3f6d9fda5cefc9eb5159c66383c6933f26ffa11178bc9380cdaa8e3f2fc2cd178da5e5c4486647d592029e0541a35722457599f1c7a94cf1a16e290098b17b1d5f0adfcde6bb1951b70cc7b98c64943bea78ca046ffb8de7eb56489f3e354a2e9f9da0124", .compressed_a = "02348551a2cd0121c3f6d9fda5cefc9eb5159c66383c6933f26ffa11178bc9380cdaa8e3f2fc2cd178da5e5c4486647d592029e0541a35", .hybrid_a = "06348551a2cd0121c3f6d9fda5cefc9eb5159c66383c6933f26ffa11178bc9380cdaa8e3f2fc2cd178da5e5c4486647d592029e0541a35722457599f1c7a94cf1a16e290098b17b1d5f0adfcde6bb1951b70cc7b98c64943bea78ca046ffb8de7eb56489f3e354a2e9f9da0124", .public_b = "0401fe612c7fd9c65b3fbee19d21497b65c716968212a36a587e8ca0406ecff7c3161573da8fb6232908e33554e593a3bd86cf68701a1a5fef7d8dc83582783ca0ef1e0d16e1e01422c58370c0b78812d779fe5a7da5685dab772fc92cbaef0259affdd37d2dd4c05ba9bffa2e", .secret = "792d3b69cd2da928b586290af9eae5e794f4ef98c0d3be06991afc9125b44d287a2a8315c7112e6e76c32d08b4fd5943d9de17f7191d" },
    .{ .name = "prime192v1", .private_a = "420651ae1bccfd278bbf9984b79881dbf166f9ffb54c1dc4", .public_a = "04b4ff6a4c639262eae9f8a080538b6596a3a20760f06a100508161830b42181ca60bc1226530e6f82dc5b2ddb979f0360", .compressed_a = "02b4ff6a4c639262eae9f8a080538b6596a3a20760f06a1005", .hybrid_a = "06b4ff6a4c639262eae9f8a080538b6596a3a20760f06a100508161830b42181ca60bc1226530e6f82dc5b2ddb979f0360", .public_b = "04ab1f1b71f9032cbf786961063c740d271d97f5e3a23277e2fd3455b0bdd3b2f96d895a2750bb91b69f5bf1e84280a93d", .secret = "a0104ccc950c579d81a102ff0610b88db8a22720e86a7c44" },
    .{ .name = "prime192v2", .private_a = "743b345a6983f50921e48d96ab07ba8cfdeb7e88a5293a59", .public_a = "0438c27e06140a2e4a7b02f39b2ce0623dfa27b8f3e791c7d422d70c481bb0756bc21e3446df18f10702c9a7831c629ccd", .compressed_a = "0338c27e06140a2e4a7b02f39b2ce0623dfa27b8f3e791c7d4", .hybrid_a = "0738c27e06140a2e4a7b02f39b2ce0623dfa27b8f3e791c7d422d70c481bb0756bc21e3446df18f10702c9a7831c629ccd", .public_b = "043040b6809164a8050951f0edb7e834c7905f00d84eadc13a59f3c9f411f55bd11f323b8054c98bc37fab9b08d03fd39e", .secret = "3a13976f069ec3f214fbea9e38fef5dc5b5ea5ec97911fb9" },
    .{ .name = "prime192v3", .private_a = "7be40bb55ec63d231733627cf20728cc68c56f4191dff886", .public_a = "042bcfd982d6573ac850836ab06f4fff353418429919ba17f27ba22d255f19ba8d608cb170739b37f316ceec2ef14014fd", .compressed_a = "032bcfd982d6573ac850836ab06f4fff353418429919ba17f2", .hybrid_a = "072bcfd982d6573ac850836ab06f4fff353418429919ba17f27ba22d255f19ba8d608cb170739b37f316ceec2ef14014fd", .public_b = "04f976a3e962c7070622b3e39a9d2ac855983ab1ffc35de2d374073f5a5739a94d6090a9cb92988b111f6dd5a3fa91f658", .secret = "c702d40dc320b0f103a8b399249a3dba8fbaa1e518b10117" },
    .{ .name = "prime239v1", .private_a = "432c0f7f208dfdda5db3a19de5ff27b2004f013fabeef8a95a0274828154", .public_a = "046181e2aaa8c3943786fee38ec1c447e35e85def1f77fa447d8282b1582dc314b257e6a3a34da36bdb87534bcd66677e9352a4b2f7898f5f91232357b", .compressed_a = "036181e2aaa8c3943786fee38ec1c447e35e85def1f77fa447d8282b1582dc", .hybrid_a = "076181e2aaa8c3943786fee38ec1c447e35e85def1f77fa447d8282b1582dc314b257e6a3a34da36bdb87534bcd66677e9352a4b2f7898f5f91232357b", .public_b = "0400db620241517dba0f662faeb124f335bb8307efd673c2d5030d135971f60e6a68b7be580e01ecbd1131a0fda1c1ccb635f4960ac9755808310aaad8", .secret = "6f916aa3a98a017b02c624b38cc837a7b0a23416b85268d2d59fcc985afb" },
    .{ .name = "prime239v2", .private_a = "654e3d0efb42977398282d9c12289fae33cd772f72926ea11de2321aec94", .public_a = "047690b82ff866320433d0c6757f1ab6ae3d7587d0271c238cd9ddc368999878bd41faf52e4bcac2a07c67148dc668e5399673bf9e416404359b3d03ae", .compressed_a = "027690b82ff866320433d0c6757f1ab6ae3d7587d0271c238cd9ddc3689998", .hybrid_a = "067690b82ff866320433d0c6757f1ab6ae3d7587d0271c238cd9ddc368999878bd41faf52e4bcac2a07c67148dc668e5399673bf9e416404359b3d03ae", .public_b = "0415a5ce8c181a4b4182f5513ab714b0053a1c9d58ca59ce6ca063fef7456e5a50ec805e9800f5c90c66f8575a6e5ddf71bc23ed75ef764b8af07eb849", .secret = "5de7b32a37c827431e9c5c0d0a5d58db460aa479e1c99b539500b413c250" },
    .{ .name = "prime239v3", .private_a = "515d12bfe23bc319f3e3dbdbba82a928456b4044e437a1c2fd688dae7596", .public_a = "047a7b889ad3480f65e395fb25cdabaedec52916080fd5a41943fc61e7a9f708b7a5f26e2c6eff84a4ed603cc814a41fb2c3ff0a995cd92d3c48663852", .compressed_a = "027a7b889ad3480f65e395fb25cdabaedec52916080fd5a41943fc61e7a9f7", .hybrid_a = "067a7b889ad3480f65e395fb25cdabaedec52916080fd5a41943fc61e7a9f708b7a5f26e2c6eff84a4ed603cc814a41fb2c3ff0a995cd92d3c48663852", .public_b = "044e82fc07a0e15320b789f72ca6269f5e39bb789fe595b0d304edd7d2d5e066885995f4dd751ab5e43afb6a3802639cc6a383aebdaac03f3eda04977c", .secret = "64d95967ec76bd1e43c0c70e1edba7f4542248c5bfece520843698c132d6" },
    .{ .name = "prime256v1", .private_a = "8f6a2bdef972cbf7c6c0eb8470e5befc78c8cc63abb48fdbf0575a8594631219", .public_a = "04d6f65bd86f244b59f854fbceaf4d2518cfe4e9de4830c9c33972c4b08344b6c911ede9f966b1a9febac471461df5c9509ffffd972445f5f4be69dd7c05441227", .compressed_a = "03d6f65bd86f244b59f854fbceaf4d2518cfe4e9de4830c9c33972c4b08344b6c9", .hybrid_a = "07d6f65bd86f244b59f854fbceaf4d2518cfe4e9de4830c9c33972c4b08344b6c911ede9f966b1a9febac471461df5c9509ffffd972445f5f4be69dd7c05441227", .public_b = "042c90198e60644b2d63696394575814a6522ae40dd10566bf85d63e69094351250d089756b4918f2a3fd227f4e1bed5637b2f2fe3d2a03f2330b398d8f3e68196", .secret = "babec4acdf0d4be516c191f42a350794bbdf9ff945436611e1508ffe35b1b45e" },
    .{ .name = "secp112r1", .private_a = "c6c5407a6f9abe82c24df09d87bf", .public_a = "04055664eedb6d69ede08e7131c8de1beccdf548e0b0b6e0bea67cbc4e", .compressed_a = "02055664eedb6d69ede08e7131c8de", .hybrid_a = "06055664eedb6d69ede08e7131c8de1beccdf548e0b0b6e0bea67cbc4e", .public_b = "04b15265d35e1f26dda42d9422b5cb50ee4cebde71d2017786b9d9ab84", .secret = "17929e3dde600ebf2801895986a5" },
    .{ .name = "secp112r2", .private_a = "36786ad92ea17105868e8903e6c2", .public_a = "04b6d421a0d6a3fb63c3a80901c9ee64ea2eb62aca3f1db822b4de2081", .compressed_a = "03b6d421a0d6a3fb63c3a80901c9ee", .hybrid_a = "07b6d421a0d6a3fb63c3a80901c9ee64ea2eb62aca3f1db822b4de2081", .public_b = "043fed1e670c7feea690acc1f9b7be5b4ab603e58a9565fc652ec632fb", .secret = "d2129a853936a1275b39c899d30e" },
    .{ .name = "secp128r1", .private_a = "4c6ea56358b5af64085b932ae50ab053", .public_a = "0464087097c9f9656d9b2cc12a923901ee941d51035d44113af1741035495312ec", .compressed_a = "0264087097c9f9656d9b2cc12a923901ee", .hybrid_a = "0664087097c9f9656d9b2cc12a923901ee941d51035d44113af1741035495312ec", .public_b = "042892ecb72bd00385f9273ae3be8c79ffa8c0352ce1de7a43d8bb4bf289871387", .secret = "bfa5f7664af8710c06294c1a543e42e2" },
    .{ .name = "secp128r2", .private_a = "2c9985dfbd7334b22b50bc3e2a8171b8", .public_a = "040d689d802351497bba2082282a44aa51b4414f25bbf0fcd571a49766dbb8b8f0", .compressed_a = "020d689d802351497bba2082282a44aa51", .hybrid_a = "060d689d802351497bba2082282a44aa51b4414f25bbf0fcd571a49766dbb8b8f0", .public_b = "045274fa5bb03530faedd8fae06c44681c5ba896e06db430474d5f33226bbeff18", .secret = "d41ec7d8ea07b6fd20715b987b7b640b" },
    .{ .name = "secp160k1", .private_a = "37c37d1d152847643cfe517622073fd04eea96a5", .public_a = "04b7959ff3481ee449d3e4a0986aa3415be18e45a1772b15af6eb8bbc91da2694fb811e9a7e6dc9a1f", .compressed_a = "03b7959ff3481ee449d3e4a0986aa3415be18e45a1", .hybrid_a = "07b7959ff3481ee449d3e4a0986aa3415be18e45a1772b15af6eb8bbc91da2694fb811e9a7e6dc9a1f", .public_b = "043bbf134cbf36565ba4cee2265ed61a9aff04a0ff2c2111f5fc07a679b46b635df69e22cf98518656", .secret = "f20112ef960bb0fc02219952b3609e87f0a203bc" },
    .{ .name = "secp160r1", .private_a = "953912d905b1966997d8d37baea9bf1c29abcd72", .public_a = "04d1ef9eb857a8db203d04ec81895eaa471431e9be8bcc75f125040cef18d6d18527eecdf4e6a56f26", .compressed_a = "02d1ef9eb857a8db203d04ec81895eaa471431e9be", .hybrid_a = "06d1ef9eb857a8db203d04ec81895eaa471431e9be8bcc75f125040cef18d6d18527eecdf4e6a56f26", .public_b = "04f5744c6cfb164bdc49e2b181d0fa07425cdf46867043168104e19bf36a4d03daaae469c85a39abe6", .secret = "ad351ccc40d9846bd54127f5f8dd90147e7c0173" },
    .{ .name = "secp160r2", .private_a = "21c6c02a23c8ae0948123b00f32c16badbcb4cc6", .public_a = "04edfc3d75380e51dcc34420d995bfe6fc250d1501a443daecef7d312d10052cc2335bb2156d87c2fe", .compressed_a = "02edfc3d75380e51dcc34420d995bfe6fc250d1501", .hybrid_a = "06edfc3d75380e51dcc34420d995bfe6fc250d1501a443daecef7d312d10052cc2335bb2156d87c2fe", .public_b = "0433a59dd8a5d4684a9a49a9652321b5089d9c99a789e927a63a94e32c2d0ffa6bdd1a9fb4a0a6c3bc", .secret = "fa0a4995203a757f9fcc5913b991f95e07447455" },
    .{ .name = "secp192k1", .private_a = "9f33bbe86afec3b966717f94faf38113d6764a5134c38d12", .public_a = "04d4d04cbbab468a510a0ccf7c5a695e8b77e607e92daa40190a0060404c61d48ae7605c194df6280b50c4d10ff1579c3f", .compressed_a = "03d4d04cbbab468a510a0ccf7c5a695e8b77e607e92daa4019", .hybrid_a = "07d4d04cbbab468a510a0ccf7c5a695e8b77e607e92daa40190a0060404c61d48ae7605c194df6280b50c4d10ff1579c3f", .public_b = "04ac3d0eff56a466f6fd65279a35c089515dcc9adad59cad417c4fd54338b8878f6b6afb6e252d515498b82eb82c77ac52", .secret = "a9932246a246ff62f3d7d9b03a2cbc54cb5826621db71128" },
    .{ .name = "secp224k1", .private_a = "2515f34ff763f5622e4e45b12bde880b6478030dfd6afe62160aa007", .public_a = "042f73004a85bcbf3dabd8f71bfc05a8a0c127db3cc8978e8f9d0538d50c63956450bc00af8453e8f7827cf580181e3a18b9ff5fa4f15d339e", .compressed_a = "022f73004a85bcbf3dabd8f71bfc05a8a0c127db3cc8978e8f9d0538d5", .hybrid_a = "062f73004a85bcbf3dabd8f71bfc05a8a0c127db3cc8978e8f9d0538d50c63956450bc00af8453e8f7827cf580181e3a18b9ff5fa4f15d339e", .public_b = "04cf78508d5ca207e529979ebf81007f4e6b96a2ae148e257729bcc61cd219a2476ceeffd6affeb29539d7e4e71d4850515a6d4a009881041a", .secret = "c7fc697de667e9d77efc2b2d86a048fa0b30dd6965edf58347d80e87" },
    .{ .name = "secp224r1", .private_a = "a3c4084ac5b332926e53e831c8a3895d16d37b5f60a2a9574adad4f6", .public_a = "0497998dc912172dbc1091352486f30a619baa3457c9bb3cc00fba5bf00f00f299df57fe98d90eba83f820f07bd6e6cada199b94834101434b", .compressed_a = "0397998dc912172dbc1091352486f30a619baa3457c9bb3cc00fba5bf0", .hybrid_a = "0797998dc912172dbc1091352486f30a619baa3457c9bb3cc00fba5bf00f00f299df57fe98d90eba83f820f07bd6e6cada199b94834101434b", .public_b = "0437e0ff12cda28a288f9d7ab323603dc6b3db46f634b5adb41ecf37b34c829d4569ed3a6c2f5b94517fd20a51e3761d756679b4d01a32a565", .secret = "7d2c7678e58ebcd702cc052c7830efa765c947a408ee4f523362ef2d" },
    .{ .name = "secp256k1", .private_a = "c9992c8f90827b6f91c0fe377202bc94b6567827dd4a035674919805027e667c", .public_a = "04d23a0ec8a1d4e50e129b9cb619b3e86be5e147aa8b7ae0151b0d14d8a45ea4fc30bdbf83ecba12928322f62f11455602a5574b6af89be3015036c4ad4477bfd2", .compressed_a = "02d23a0ec8a1d4e50e129b9cb619b3e86be5e147aa8b7ae0151b0d14d8a45ea4fc", .hybrid_a = "06d23a0ec8a1d4e50e129b9cb619b3e86be5e147aa8b7ae0151b0d14d8a45ea4fc30bdbf83ecba12928322f62f11455602a5574b6af89be3015036c4ad4477bfd2", .public_b = "04b3228adacb8c845532037aa412305048dd843bfb3faef1ccccb1f1c5e9c131639e44f80484cf2bf59a0e334ef1fdcb5b13de835a47b4c8404c195c182edb3cb5", .secret = "e403dfac2b4fa0d99641125c59e6bae95345f0e02e1af9ae544776388809057e" },
    .{ .name = "secp384r1", .private_a = "4a710fe05c0a6e57cc7d67d62dab741b222bcb5e3f0dde105557e324eee705d3d598e914e38411d03a175920ed7cdff5", .public_a = "041e1ea9937b28124c375d39a07fd95d364e1a626a61fe73a76f84a9e628db140bb1360d7e82a755597426f3e2847b2b4dfa6246f33aa0d964ea80d6cc02c9b5de5187fb2059897185dd347438225fcffa74fb1d40a00c7394bc67d6eeef78d057", .compressed_a = "031e1ea9937b28124c375d39a07fd95d364e1a626a61fe73a76f84a9e628db140bb1360d7e82a755597426f3e2847b2b4d", .hybrid_a = "071e1ea9937b28124c375d39a07fd95d364e1a626a61fe73a76f84a9e628db140bb1360d7e82a755597426f3e2847b2b4dfa6246f33aa0d964ea80d6cc02c9b5de5187fb2059897185dd347438225fcffa74fb1d40a00c7394bc67d6eeef78d057", .public_b = "0487d3051ec611a19d5ce2c526cd7fc47eaa5f45e1dd63cd4db80dd0af0874d6de70b23a640a67b485b014745af9ef72f4894e569363a8b2bdc2458fec434754ee5324b6be42487763693e73f3464c2c8164dbc7540f04caa8fc54129daa668724", .secret = "0e2e61c52189974d605775215cd37073ca2d66b3288e34a98974689920f0b2e4e4820ef43a7bee0f4a4e77de7d0f26f8" },
    .{ .name = "secp521r1", .private_a = "119e2d8df612b3103c0bd65aff099c114e6268d903ffa811d8af5a360ac3d860b94db4168629fc6d246fde309680ff5bd9d2f8aea8963a2937b3957af01187fcfc", .public_a = "0401315bf66ced91e5b403c2e5dfea24e3c67aa49cffbf5394ba34b1c9a311f996c013a0ee066dc7fb1c2b85de8644aee4642bdecedf455de6fcaa8104ca65458c09dd0036c6cef68ef9a25d5f1076b4c6b72b100592d72636f007a8327b954b3efb08099f7356ef23ad0220561a6bf96b07a96c7c2b98d91985e2555cd6e519dd9827e4e0", .compressed_a = "0201315bf66ced91e5b403c2e5dfea24e3c67aa49cffbf5394ba34b1c9a311f996c013a0ee066dc7fb1c2b85de8644aee4642bdecedf455de6fcaa8104ca65458c09dd", .hybrid_a = "0601315bf66ced91e5b403c2e5dfea24e3c67aa49cffbf5394ba34b1c9a311f996c013a0ee066dc7fb1c2b85de8644aee4642bdecedf455de6fcaa8104ca65458c09dd0036c6cef68ef9a25d5f1076b4c6b72b100592d72636f007a8327b954b3efb08099f7356ef23ad0220561a6bf96b07a96c7c2b98d91985e2555cd6e519dd9827e4e0", .public_b = "040004f7a1569f2fed007a4251232e0f42d9fdd068dd97fc02b3f804f5d75a2b9ebb2bc521fd8993f0780f1e37e402cb104a89bffc106a6d78ba69d07a303a18a590d60172961f1300912b5df3740c778b90738c726a0714cbda17462c4d67ba76727488e96bac916ae78dadd79dd43d7e9cd5baa0d8e003725437f4563e3982819a6849ce", .secret = "00512eef7372711e297ea486f4ac0b4041975096eb3fddc1e3aaaf9aad366ee4985791d094289179ae94c21d578370b9b42b437d85125ab3c74503fa85a6e59aa6fd" },
    .{ .name = "sect113r1", .private_a = "3ce5ff8c8d58dab4c7f824f6330e", .public_a = "040127ab8da7c4f758ea75b3dea26b79006e7d19678b5a699bdbd4aee2449d", .compressed_a = "030127ab8da7c4f758ea75b3dea26b79", .hybrid_a = "070127ab8da7c4f758ea75b3dea26b79006e7d19678b5a699bdbd4aee2449d", .public_b = "0401e5fd44816b107c1411f1eaa2c15700517f4393ac849ffe2a1ff84642b6", .secret = "00dc026a9195cc6d62acdc35122715" },
    .{ .name = "sect113r2", .private_a = "aec7b95b9d5a212bebec93cba22c", .public_a = "0400c14f956bbba37b245b68daaf125300047ebc54209ebfb2e2d421051bae", .compressed_a = "0200c14f956bbba37b245b68daaf1253", .hybrid_a = "0600c14f956bbba37b245b68daaf125300047ebc54209ebfb2e2d421051bae", .public_b = "04017d82677fd22d933b8c5860c95f5301b29008da50fb63ea14f8cfae45c3", .secret = "006665202b21518452aa8f84bf6485" },
    .{ .name = "sect131r1", .private_a = "037094296897c394668ef652125c33dcc2", .public_a = "0400692b9a6c450380b920a2db7d0d373d76062c7900efab6be7c995f4632c0336a1f4", .compressed_a = "0300692b9a6c450380b920a2db7d0d373d76", .hybrid_a = "0700692b9a6c450380b920a2db7d0d373d76062c7900efab6be7c995f4632c0336a1f4", .public_b = "0401910b9432040905c98ef16d4f8d24d9bd00ad789e52566ac96b1e3508368c888613", .secret = "07caf98867d14963086aa9643cd02d36e1" },
    .{ .name = "sect131r2", .private_a = "025401d9de2008d4e1eefc85d287271d4b", .public_a = "04042dd1ae55fd5d193cf3121818398a5c78041ca4411622110177d0ef1af8048242ef", .compressed_a = "03042dd1ae55fd5d193cf3121818398a5c78", .hybrid_a = "07042dd1ae55fd5d193cf3121818398a5c78041ca4411622110177d0ef1af8048242ef", .public_b = "0404ebde3b6f3bf6d9907d2c76288032f31a022e7d6802acc5a64a3feff5d0bb8999c5", .secret = "04ee28264f519d6628775d2da4e6f663c4" },
    .{ .name = "sect163k1", .private_a = "0365f5f015d0f96088ff94af2c6ccc3acb874ece39", .public_a = "04068d483d1cd127056f978a6a55ebf3981f73d5296901a0eb859e4b5db6d69e2066a94251594243658be1", .compressed_a = "03068d483d1cd127056f978a6a55ebf3981f73d52969", .hybrid_a = "07068d483d1cd127056f978a6a55ebf3981f73d5296901a0eb859e4b5db6d69e2066a94251594243658be1", .public_b = "04012df4c06e690e28b43b49a20aca209245992daa2800b0c960cd4df86ea17f61661ce02ab23ea15758cd", .secret = "0028f174ec40cb4a82c4ed21066ce49caa52af50ca" },
    .{ .name = "sect163r1", .private_a = "034f5cb8eab63879ec002fba9b0042aa80aa29adf9", .public_a = "0406d1cbea037c320f0c1d9aafed64c35db52a50f54f0418a3d10d65e55bcd2e971c66f7b7bda12c7ceb22", .compressed_a = "0306d1cbea037c320f0c1d9aafed64c35db52a50f54f", .hybrid_a = "0706d1cbea037c320f0c1d9aafed64c35db52a50f54f0418a3d10d65e55bcd2e971c66f7b7bda12c7ceb22", .public_b = "04067ba0004cd317b6cc6a1240dbe864240c2c185352008b78c6a37b5e14e406100d28e73253e6a5459f05", .secret = "06cfaef3cd222a06392c8596db33dfa94c88c837cd" },
    .{ .name = "sect163r2", .private_a = "92bfc5e06e682c7a7e07ffc00dbcc59dbbc3641c", .public_a = "04036232f59d64d0ee5d7ea10284dee97debcd6805bc06747d13198669f3007a708a242cb26e187f8114ec", .compressed_a = "02036232f59d64d0ee5d7ea10284dee97debcd6805bc", .hybrid_a = "06036232f59d64d0ee5d7ea10284dee97debcd6805bc06747d13198669f3007a708a242cb26e187f8114ec", .public_b = "0402ab39c7e7f8775becb6f81ad6ea1670ebf3d190d40211cc759a18dfec0d1241c256a259c13f44e60d5b", .secret = "04e18c999f6fb3b9530e2778ed9b8f38cce63569fa" },
    .{ .name = "sect193r1", .private_a = "4fbc71011460f12da014ca1def6339eb342b3e8350a08094", .public_a = "0401a27148c876d5a0e74e25b655e13e0404e4d09b2de9a3803301cb387ba5b76c5b73ea21b06dad6fa43fcb5cc1ad9b886237", .compressed_a = "0301a27148c876d5a0e74e25b655e13e0404e4d09b2de9a38033", .hybrid_a = "0701a27148c876d5a0e74e25b655e13e0404e4d09b2de9a3803301cb387ba5b76c5b73ea21b06dad6fa43fcb5cc1ad9b886237", .public_b = "040031483ca502f70f536d07fd35e6e231a14efec9a26df4e27b001f5b04787ae9c26084b77a3dcab8cfec83f4d283658ffd22", .secret = "01506924120eb5ae0984e538789f0edac3d43da70b26f02eb1" },
    .{ .name = "sect193r2", .private_a = "a073b1690994d8ec840465e660533a3ddd9690829ac0aca7", .public_a = "040027a641c26dbc7c07ecf4f01fc81b19ed0e26e0dac5a0487b016fa46548b4a4894f877296d3200e0bfb74721338bcff9749", .compressed_a = "020027a641c26dbc7c07ecf4f01fc81b19ed0e26e0dac5a0487b", .hybrid_a = "060027a641c26dbc7c07ecf4f01fc81b19ed0e26e0dac5a0487b016fa46548b4a4894f877296d3200e0bfb74721338bcff9749", .public_b = "04002899cc78f4287e89434fa3b19503b7e55f5b33c4f19c986301d32f961bd24b2a71f02b26a72837b93283496f433a93277f", .secret = "00ddaafea4cfc5a592b49bb38085a5cc7884f7920ddb8a3f09" },
    .{ .name = "sect233k1", .private_a = "46fb89a7f8e9980ad32aa0fd45051cb6d5695a0d5d33d88f4b877bd918", .public_a = "04014d6b28282ae260f9772133b1f76227a2b3b82972acefeaa57f4f684b18018d6af9a367567cabbb55b7e4ebfce16dd44e5048b68f2b08ac19c5ac4c", .compressed_a = "02014d6b28282ae260f9772133b1f76227a2b3b82972acefeaa57f4f684b18", .hybrid_a = "06014d6b28282ae260f9772133b1f76227a2b3b82972acefeaa57f4f684b18018d6af9a367567cabbb55b7e4ebfce16dd44e5048b68f2b08ac19c5ac4c", .public_b = "0400f6446f4c54a374a6ebf213467d1b687a9c588bb90fd8615cee73bca1a30051378c65d7ed06677fee7909fbeee80985283c21d0660efa81692c1182", .secret = "0109a29e6947572d2df4ad05fd2f811f37526b13195fed94493bc712ea2d" },
    .{ .name = "sect233r1", .private_a = "7ae2c1cfdbb49c2f0a8ec2dff89f6bc67fb5b40d3cabcaaaafc20e3d24", .public_a = "04010a5dd4e0567d1165b084d2c23b68be3c1dcd69ab6450ada7190190764c004c43e27f478b699d43844c2d6a0c4d854bf49679fb91eb9961aaf962c7", .compressed_a = "03010a5dd4e0567d1165b084d2c23b68be3c1dcd69ab6450ada7190190764c", .hybrid_a = "07010a5dd4e0567d1165b084d2c23b68be3c1dcd69ab6450ada7190190764c004c43e27f478b699d43844c2d6a0c4d854bf49679fb91eb9961aaf962c7", .public_b = "040147694954f49f836213ce808ca17c422c624badaa960d34feed72fd0b62015f3e4171821ab5361273432e7e67dd93135d4dd6efba4e6accd4ca6641", .secret = "01f76d4b62cdead1405466dabed3f01ac5ebc7b8284ca22c66d75eef6e43" },
    .{ .name = "sect239k1", .private_a = "0dada9ca2d1b64c810ff7f25b0d9a950d9aa40d0f1e859b975442dfb3175", .public_a = "0400f25085c41ea0c624054bbd8904f9da32d4e3978e19c3174629d0c68fca4c1402e7d20242b34d312db9a94a6909474c3efa9f4a46207068bd7b6fe1", .compressed_a = "0300f25085c41ea0c624054bbd8904f9da32d4e3978e19c3174629d0c68fca", .hybrid_a = "0700f25085c41ea0c624054bbd8904f9da32d4e3978e19c3174629d0c68fca4c1402e7d20242b34d312db9a94a6909474c3efa9f4a46207068bd7b6fe1", .public_b = "046990ca1060cd538fad84485c41a73b89e7e6aff1885586b59f925643e709163413fc4ae003fd7de55be7d9c2538f48e7ec41bcfca1b0b21177c2f743", .secret = "528e3f625a867fc9860c32137f5ce49d73771da424a19450a35a4a973d7b" },
    .{ .name = "sect283k1", .private_a = "b9c91d07acc043306d4a7ebc4b9d41f957e5754e51e4124579fa7a4a0ee6f5ab359ce2", .public_a = "04011da144035ff8db893b36b28287660a2e3df00355dc6eb08ee6186c7222fd78613840dd00a485114a33a9edac61cf262cea5509b25fc20ed88e45d5d3122e098b03a2c293815a05", .compressed_a = "02011da144035ff8db893b36b28287660a2e3df00355dc6eb08ee6186c7222fd78613840dd", .hybrid_a = "06011da144035ff8db893b36b28287660a2e3df00355dc6eb08ee6186c7222fd78613840dd00a485114a33a9edac61cf262cea5509b25fc20ed88e45d5d3122e098b03a2c293815a05", .public_b = "0405511f176ea9e8457486d69b2a6dc5554aabddad0357857c73d4971bd41a8b3c57776a3601a3596bb749ef9fb7602b745b3a3cd2d6aada8e2104dd84aca0ea1708da80633566b206", .secret = "006d3e3e29e9e5e6c02c29efe8b3b4234f8f741b9c0c046774b6ea77c36bd01871114dfe" },
    .{ .name = "sect283r1", .private_a = "017f9d096b962ba3cc81e3cc13289d171d0355ab11f8838459c31cee33c3c4d83bce9a7c", .public_a = "04026f4615f14eb88f5a8d549a319c4d08ca3cc3eaf16797c36ce91ef8a73dd3679610b23500675c35ef7c96b27a6e32861c5206dd31429d0f0b6e416913f65c9bd261b4b733b26abe", .compressed_a = "02026f4615f14eb88f5a8d549a319c4d08ca3cc3eaf16797c36ce91ef8a73dd3679610b235", .hybrid_a = "06026f4615f14eb88f5a8d549a319c4d08ca3cc3eaf16797c36ce91ef8a73dd3679610b23500675c35ef7c96b27a6e32861c5206dd31429d0f0b6e416913f65c9bd261b4b733b26abe", .public_b = "040773ad2e4687276ab29386d54eb036c2b86a4e0b93ae430dd9ca5952077dc391eccdde1a056fa266601aac6312f40ebee3384f0954151377f52f289a034eaf07707ba32e97573d33", .secret = "02661a835b99b05fd75e1d7323743f06dbe43b2a1987b37305c3645d7bf317dd9e064955" },
    .{ .name = "sect409k1", .private_a = "1a795a82685c800f305d0f87a21ee2a4ada9549919e8e54085e5e75685bed706fcdb2897fba02eb1a754e5487b201770f93045", .public_a = "0401383099d3ad1a0f1cfd6c379e26091f3d6d3e7e5cd517d04a622f61a314c3a2b92fef01109e288948fb95347854b468637a7894015e82b2284d9a03b882c37a82c21d4c8df88c5f100544cd09f19b83a558c523e4672683c95607bb6866b6af1ae4d256dd170ebf", .compressed_a = "0301383099d3ad1a0f1cfd6c379e26091f3d6d3e7e5cd517d04a622f61a314c3a2b92fef01109e288948fb95347854b468637a7894", .hybrid_a = "0701383099d3ad1a0f1cfd6c379e26091f3d6d3e7e5cd517d04a622f61a314c3a2b92fef01109e288948fb95347854b468637a7894015e82b2284d9a03b882c37a82c21d4c8df88c5f100544cd09f19b83a558c523e4672683c95607bb6866b6af1ae4d256dd170ebf", .public_b = "0400bb9da2e49c91a1dcccdf6b8475b4e3d434288f20a3403a94ba3e98d2a387409fe7150dcff036e6ae4945901236fadcc9957ea6010a7a21cb88f54df5308e2cacf5b4e67925b07e93491bc9e9269b94f7ac83c16233d8ce65bcbf893a86e56e68c995d9268a6ad3", .secret = "017ea5e9ed835b810ee94d74472de1c67e6a40a2fb483fb66f5ae7b8d6264bb5cfa144cb45b1002764d2c9dbeb11a48014ef8f5c" },
    .{ .name = "sect409r1", .private_a = "304f70493daee888723c1a3d8f704ae69d40329108df517ba06a1b4d820d78f74216fffc1292af27d02a1563217a72ede085a9", .public_a = "0400b736f37d521acb8df5f87a1f00c87cc8ae26133d9d22af2a13d5971515d4b0c6677cc528af2d4e3c4055782573a69b5db16659014cde5f26ef13c1e51ba42d944ecf5e782bdbbc1d4a604b6dc59bb25044665e683121c86b32491ff231c7b50d72d73868b5512b", .compressed_a = "0300b736f37d521acb8df5f87a1f00c87cc8ae26133d9d22af2a13d5971515d4b0c6677cc528af2d4e3c4055782573a69b5db16659", .hybrid_a = "0700b736f37d521acb8df5f87a1f00c87cc8ae26133d9d22af2a13d5971515d4b0c6677cc528af2d4e3c4055782573a69b5db16659014cde5f26ef13c1e51ba42d944ecf5e782bdbbc1d4a604b6dc59bb25044665e683121c86b32491ff231c7b50d72d73868b5512b", .public_b = "0401e23bc8e64b56ee75ffa041140104c987db97aa0c8ae762680e483a20f590cb0be0a39f96eb1eb0eb17845cf7662deec312d7570027434daf9e52d7212bd357c4b862649ec4513d473ad97ba74f7000240cfc415eb01314a371d2026ee9bc8251161b8d46538735", .secret = "013eb6220bcef1975461032c71d5f1b230ac0069cb1553198e3334d44253cc5054db3eba26c40d1563cee0622bfc8227c2f2ec6d" },
    .{ .name = "sect571k1", .private_a = "0162758bef0da10afd6c39ed110ccb3871aed6261636c9f1cade1bcc36c0a8bd8f1bc3ae890391656f2e90921c4edbfe4220c5a095ac95b583198e99f14655324b5c5be2ed4f0c0a", .public_a = "0402cf940118ff768d4c7ca278637ccadab64812a020147019b22dc798f3e3649351da21d51893216cb2ad441735534078134fa8f46368c20203ec9f627e06edcd3a38e1f9c60579dc0287450de984ec7bf9262be483fbaf74d9be2f847e3007da9508d5f563a607785ae83d0be09e6c7bf07c7db7c619af78f2af0066e6ee1ce48d40554cecfd25ced5ae9da89cd740a7", .compressed_a = "0302cf940118ff768d4c7ca278637ccadab64812a020147019b22dc798f3e3649351da21d51893216cb2ad441735534078134fa8f46368c20203ec9f627e06edcd3a38e1f9c60579dc", .hybrid_a = "0702cf940118ff768d4c7ca278637ccadab64812a020147019b22dc798f3e3649351da21d51893216cb2ad441735534078134fa8f46368c20203ec9f627e06edcd3a38e1f9c60579dc0287450de984ec7bf9262be483fbaf74d9be2f847e3007da9508d5f563a607785ae83d0be09e6c7bf07c7db7c619af78f2af0066e6ee1ce48d40554cecfd25ced5ae9da89cd740a7", .public_b = "0401e788759aab8fa278feb1dd8fd63a2adda5cab07497a614fbb4f5b3def46a250a96f060db3605b47527842eaf3747ed246009a0e9702ee8ee0800be69491ceddc140be871863071048c8c076f996dffbd9711a7bf58a99613e2f9d8bd706fc69a6b82014b4c6398ab8a3039a386884d88a5a2ccda4f258fea09d5de4229706fc6a5ae4b583ae52767a781c4ed0f06aa", .secret = "03569bcce295d5e28868d398c61be991412ab8959d9e44abe61fc15cd8fa7292d8d333feb9a2880ef26ec1dde48bf876c544561441d8266127d3b418255b671d9715d20d33994754" },
    .{ .name = "sect571r1", .private_a = "02ed8b361490cdceed0a1c3b87c7d0829987ad10829c29714484bbbcf5957bb04d11d29f0647a71e390af7286de33d3a6921df91e1fc25c9110eba2a960586e08a2a1fd96e42d8a3", .public_a = "0400bc217402b10a5ce8cf799829cb3fc70071c000e53f411a4683764e0e6365b230df0331176f7f7c484a4bda2f87129f17785e5b7d3dd1e0ba8bb00575d4aad16cce973426c6739104fcfdf4c78bb804d09b69d6700f0ef06562ef7852c552a0128599b0e2412e5bc07ac7d66ccddc9440fec2faf3fb1838749dc62df22d6b1dc56ca0f22b3e22429eb8fff0c4fa2f79", .compressed_a = "0300bc217402b10a5ce8cf799829cb3fc70071c000e53f411a4683764e0e6365b230df0331176f7f7c484a4bda2f87129f17785e5b7d3dd1e0ba8bb00575d4aad16cce973426c67391", .hybrid_a = "0700bc217402b10a5ce8cf799829cb3fc70071c000e53f411a4683764e0e6365b230df0331176f7f7c484a4bda2f87129f17785e5b7d3dd1e0ba8bb00575d4aad16cce973426c6739104fcfdf4c78bb804d09b69d6700f0ef06562ef7852c552a0128599b0e2412e5bc07ac7d66ccddc9440fec2faf3fb1838749dc62df22d6b1dc56ca0f22b3e22429eb8fff0c4fa2f79", .public_b = "0402cc72fa05c9176706a062ca96b63473ad03a6eecc7476448993c68c947f7a8d5a32bda1afb75d235ad17bedd626258f92fd1d3741b3131127d99943ddbd709f597b9c117fdecdba0181056c4ef403d460dd444413330dd18abff114c2e53d3ae9846ddfc0079c6978dd7691ccf397b801dd0226fc9a2095f153c8360ed234fb20cfc8146405536607e51a624d2e71a0", .secret = "062ce02559fbac5ba87a14c809ee07b1ec2a09036b13a6f8a1d0b4936b13bbadeca9ad6204947e83d71fd6cf474e63ddcc20460b37ba219023a6b60b9e97400d0897bcd75604e248" },
    .{ .name = "wap-wsg-idm-ecid-wtls1", .private_a = "fa9e8e0761968078708c24e3eaae", .public_a = "0400ac0ba1037a3edcddb3909f0336db00ff8a5178d6a45f2ea8eaf2cd4a09", .compressed_a = "0200ac0ba1037a3edcddb3909f0336db", .hybrid_a = "0600ac0ba1037a3edcddb3909f0336db00ff8a5178d6a45f2ea8eaf2cd4a09", .public_b = "0400d3cdedcd68567e74427b9cbaf04500629fece081b0c3503dfe9f248fa5", .secret = "0104c2e9f88106d6dee5d9bd9b2393" },
    .{ .name = "wap-wsg-idm-ecid-wtls10", .private_a = "252e68b3f6e6e1219adfb7e3c539f44e8e7904045c9b4fe9617fbe6260", .public_a = "04003b471b8dcb8ac50041f93c10d081bdaecca1c01daddf92c02e9aa49b470058a65b514c2e9eb5cd43655120246d2212931297af010b3cdc4c60634b", .compressed_a = "03003b471b8dcb8ac50041f93c10d081bdaecca1c01daddf92c02e9aa49b47", .hybrid_a = "07003b471b8dcb8ac50041f93c10d081bdaecca1c01daddf92c02e9aa49b470058a65b514c2e9eb5cd43655120246d2212931297af010b3cdc4c60634b", .public_b = "0400e85c1b1e649ffa951e8f1154c7ee3f2109d1afa0753b1f3e0f1d31786b012b8ec825f51ea447b552eb949e310367a4fe1b285475816398b5ba81a3", .secret = "011d9caae64f7bb237b9e3e641042187635133ccda6efca7bcda421ba155" },
    .{ .name = "wap-wsg-idm-ecid-wtls11", .private_a = "24149faf70f4f1786bce4a61418611abeb3483d9d62c51ee3cdc12fbdc", .public_a = "040008b8d296bb0d8393375f8e57c2704491056dfbd66613f32f97f7ab045b003d5d303d50fa7461398fc8d1fa82749fa3a0b416d8af7a01aa924c3ced", .compressed_a = "020008b8d296bb0d8393375f8e57c2704491056dfbd66613f32f97f7ab045b", .hybrid_a = "060008b8d296bb0d8393375f8e57c2704491056dfbd66613f32f97f7ab045b003d5d303d50fa7461398fc8d1fa82749fa3a0b416d8af7a01aa924c3ced", .public_b = "04019290b0bc2c9459974eb53469b0c79c4fc87a935f2463d96b1cb3c1fe4600b9f5b315a082658c3620f7845e56838519acd0626995e1fe80fda7f638", .secret = "00e2e1926cf00a32dea33bbeef3fb0e14babc8a7c2425a944da71e53dd7b" },
    .{ .name = "wap-wsg-idm-ecid-wtls12", .private_a = "bda95a1dfc3a43c1987c3c8121ae3ec37d32b5b7a8b6b1bd5f5642a8", .public_a = "041cfba0191003dcd4fb5901d04012a1a0f4c489601c00cc24e7775ab1e322ac17a46ad87fbaac97220913a051c28df8ae365f09a6b709cf3b", .compressed_a = "031cfba0191003dcd4fb5901d04012a1a0f4c489601c00cc24e7775ab1", .hybrid_a = "071cfba0191003dcd4fb5901d04012a1a0f4c489601c00cc24e7775ab1e322ac17a46ad87fbaac97220913a051c28df8ae365f09a6b709cf3b", .public_b = "0416a2aff0610dc1ec0f494f9a239ff7428fa27cefcb0b525396eb0b89d099c23b56864b19aa899ea4147436cac60ff6c5bc40e42a274aec14", .secret = "1d5198b7d1ffd830596da5bbad87875acb57bbef3b1685022a8f5eb3" },
    .{ .name = "wap-wsg-idm-ecid-wtls3", .private_a = "0309761cd40ca33c977e54a71e8f11ea4b665c58bf", .public_a = "04051dd0db83c8cba85080df481b99fb41b6a101cca702c73d184034bf8aaf705dab54643db43fbf133e19", .compressed_a = "03051dd0db83c8cba85080df481b99fb41b6a101cca7", .hybrid_a = "07051dd0db83c8cba85080df481b99fb41b6a101cca702c73d184034bf8aaf705dab54643db43fbf133e19", .public_b = "0405f51aba13e7b3bb1a8aef804e104f25b1747a22040201f576479033b746a7b767c041553eb020abceb6", .secret = "07125c324f89110d10d08865cfb44a54d438d04c1d" },
    .{ .name = "wap-wsg-idm-ecid-wtls4", .private_a = "558a167ed53694a17794c15d7330", .public_a = "0401c31c8e447cd9cba20f119ea660b701e972a27dbc9a6dd716ba8e0f80b2", .compressed_a = "0201c31c8e447cd9cba20f119ea660b7", .hybrid_a = "0601c31c8e447cd9cba20f119ea660b701e972a27dbc9a6dd716ba8e0f80b2", .public_b = "040167e2492240fcb14fd856cc138757003e607f9cdc853a40226ca8fb210a", .secret = "00af09839f23d871536ad9be1ad42d" },
    .{ .name = "wap-wsg-idm-ecid-wtls5", .private_a = "e91d8a4bd724315144bea86b66071b5da86d3f81", .public_a = "040611dbeeda4b480250cc2edf55652a425bfb67f0a4060ddff359cfd52169f61005ff1ec004d99c936e19", .compressed_a = "030611dbeeda4b480250cc2edf55652a425bfb67f0a4", .hybrid_a = "070611dbeeda4b480250cc2edf55652a425bfb67f0a4060ddff359cfd52169f61005ff1ec004d99c936e19", .public_b = "0405ade73c600205eb6a580e8e2768279dc26965943602b1dc1a085623c53bb7234f1faab688cfa7a84d16", .secret = "044033a6c62afbaf7f2f21f8211ffb06fc58b8838f" },
    .{ .name = "wap-wsg-idm-ecid-wtls6", .private_a = "50f3223bc581e02b7c52a1336702", .public_a = "048cf266594a31794fa5a6ca8c06691f02ce1c14b30e8905749191c763", .compressed_a = "038cf266594a31794fa5a6ca8c0669", .hybrid_a = "078cf266594a31794fa5a6ca8c06691f02ce1c14b30e8905749191c763", .public_b = "045d5481f4e7bc9e20b7eb160e5a5e07e8d92fc96e887a2fcbfc8e5eba", .secret = "103f8a190a01d6ec701eefddd004" },
    .{ .name = "wap-wsg-idm-ecid-wtls7", .private_a = "8d6879a6b26ac2f249c29634dec59e8d9ac7bdb0", .public_a = "0408ca20038643446f0415e87f5b431f37351b0f2c0ec88946970a851cd45956f2e2a4d5c292e2a7b1", .compressed_a = "0308ca20038643446f0415e87f5b431f37351b0f2c", .hybrid_a = "0708ca20038643446f0415e87f5b431f37351b0f2c0ec88946970a851cd45956f2e2a4d5c292e2a7b1", .public_b = "04e2e1f0e19e953d4ff063879901673d2619a6a9a48f2669dbdc456f7407387596be0bb0e88fea8c59", .secret = "83bbb84da3a313e7669751124d8ca8e83e5344da" },
    .{ .name = "wap-wsg-idm-ecid-wtls8", .private_a = "3b4362582c17bdc44d1ebc29cc6b", .public_a = "040b52002b31bbd81964e310633e31ef18919a5d37fbce6969754e8edf", .compressed_a = "030b52002b31bbd81964e310633e31", .hybrid_a = "070b52002b31bbd81964e310633e31ef18919a5d37fbce6969754e8edf", .public_b = "0408412abe5559dd0c2c0b25f2480a22dba7986c584233f1ccdb1e2d2f", .secret = "4b2974a85023b649d9b15eeb4560" },
    .{ .name = "wap-wsg-idm-ecid-wtls9", .private_a = "0b81748cc2839c3dd4a5760677a6d6c92002fa89", .public_a = "04ce8b9e7b5424eac1a80e2a8ecba51a13eb2e0aa85d1d87bb017c2f81b3a2e61fa2f7c63aed416093", .compressed_a = "03ce8b9e7b5424eac1a80e2a8ecba51a13eb2e0aa8", .hybrid_a = "07ce8b9e7b5424eac1a80e2a8ecba51a13eb2e0aa85d1d87bb017c2f81b3a2e61fa2f7c63aed416093", .public_b = "04733ae566343ef88053c457788358ffcddcfac00eb84e2873ebbe5b69f19e55bbb5d51430c83490c9", .secret = "65a1f992627592de3e5de02ddd923b10fbe58170" },
};
