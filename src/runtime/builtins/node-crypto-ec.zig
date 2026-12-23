//
// The elliptic curve arithmetic behind node:crypto's ECDH: the prime and binary fields of the
// curves getCurves lists, points on them, their octet encodings and scalar multiplication. It is
// what OpenSSL 3.5's crypto/ec does for node's ECDH class (ec_oct.c, ecp_oct.c, ec2_oct.c,
// ec_key.c's key checks and ec_mult.c's ladder), written natively, so the results, the encodings
// a point takes and the encodings refused are OpenSSL's.
//
// Numbers are fixed arrays of 64-bit limbs, least significant first, long enough for the largest
// curve, sect571r1, so nothing here allocates. A prime field keeps its elements in Montgomery
// form. Scalar multiplication is a Montgomery ladder whose steps do not depend on the scalar's
// bits, with the scalar padded to a fixed length as OpenSSL pads it, and the field operations do
// not branch on their values, so a secret scalar's bits do not change the order of the work;
// docs/security.md lists where this falls short of OpenSSL's hardened code.
//

const std = @import("std");
const curves = @import("node-crypto-ec-curves.zig");

const assert = std.debug.assert;

//
// The most limbs a number takes: sect571r1's reduction polynomial has 572 bits.
//
pub const max_limbs = 9;

//
// A number or field element, least significant limb first.
//
pub const Limbs = [max_limbs]u64;

//
// The number 0, which is also a field's 0 in either representation.
//
pub const zero: Limbs = @splat(0);

//
// The number 1.
//
pub const unit: Limbs = blk: {
    var made = zero;
    made[0] = 1;
    break :blk made;
};

//
// A point in affine coordinates, or the point at infinity. A prime field's coordinates are in
// Montgomery form.
//
pub const Point = struct {
    //
    // The point's coordinates, meaningless at infinity.
    //
    x: Limbs = zero,
    y: Limbs = zero,

    //
    // Whether this is the point at infinity, the group's identity.
    //
    infinity: bool = false,
};

//
// How a point is encoded: POINT_CONVERSION_COMPRESSED, _UNCOMPRESSED and _HYBRID, with the
// values node's getFormat passes.
//
pub const Form = enum(u8) {
    compressed = 2,
    uncompressed = 4,
    hybrid = 6,
};

//
// A curve set up for arithmetic: its numbers as limbs, with the Montgomery constants of a prime
// field.
//
pub const Group = struct {
    //
    // The curve the group was made from.
    //
    curve: *const curves.Curve,

    //
    // The limbs a field element takes.
    //
    limbs: usize,

    //
    // The field's degree in bits, EC_GROUP_get_degree: the bits of the prime, or the degree of the
    // reduction polynomial.
    //
    degree: usize,

    //
    // The bytes of one encoded coordinate.
    //
    field_len: usize,

    //
    // The prime, or the reduction polynomial.
    //
    p: Limbs,

    //
    // The curve's coefficients and base point, as field elements.
    //
    a: Limbs,
    b: Limbs,
    gx: Limbs,
    gy: Limbs,

    //
    // The base point's order and its bits.
    //
    n: Limbs,
    n_bits: usize,

    //
    // The exponents of a binary field's reduction polynomial's terms, highest first, the form
    // OpenSSL's BN_GF2m_mod_arr reduces by; every curve's polynomial has three or five terms.
    //
    terms: [5]usize = @splat(0),
    term_count: usize = 0,

    //
    // A prime field's Montgomery constants: -p^-1 modulo 2^64, R = 2^(64 limbs) modulo p, which
    // is 1 in Montgomery form, and R^2 modulo p, which converts into it.
    //
    p_inv: u64 = 0,
    one: Limbs = zero,
    r2: Limbs = zero,
};

// LIMBS

//
// Reads the big-endian bytes `bytes` into limbs; they must fit.
//
pub fn from_bytes(bytes: []const u8) Limbs {
    assert(bytes.len <= max_limbs * 8);
    var made = zero;
    for (bytes, 0..) |byte, index| {
        const place = bytes.len - 1 - index;
        made[place / 8] |= @as(u64, byte) << @intCast((place % 8) * 8);
    }
    return made;
}

//
// Writes `number` big-endian into all of `out`, which must hold it.
//
pub fn to_bytes(number: Limbs, out: []u8) void {
    assert(out.len <= max_limbs * 8);
    for (out, 0..) |*byte, index| {
        const place = out.len - 1 - index;
        byte.* = @truncate(number[place / 8] >> @intCast((place % 8) * 8));
    }
    assert(bit_length(number) <= out.len * 8);
}

//
// The number of bits `number` takes, 0 for 0.
//
pub fn bit_length(number: Limbs) usize {
    var index: usize = max_limbs;
    while (index > 0) {
        index -= 1;
        if (number[index] != 0) {
            return index * 64 + 64 - @clz(number[index]);
        }
    }
    return 0;
}

//
// Returns bit `bit` of `number`.
//
pub fn test_bit(number: Limbs, bit: usize) u1 {
    assert(bit < max_limbs * 64);
    return @truncate(number[bit / 64] >> @intCast(bit % 64));
}

//
// Compares two numbers, taking variable time, for public numbers.
//
pub fn compare(left: Limbs, right: Limbs) std.math.Order {
    var index: usize = max_limbs;
    while (index > 0) {
        index -= 1;
        if (left[index] != right[index]) {
            return std.math.order(left[index], right[index]);
        }
    }
    return .eq;
}

//
// Returns whether `number` is 0, without branching on its limbs.
//
pub fn is_zero(number: Limbs) bool {
    var bits: u64 = 0;
    for (number) |limb| bits |= limb;
    return bits == 0;
}

//
// Returns whether two numbers are equal, without branching on their limbs.
//
pub fn equal(left: Limbs, right: Limbs) bool {
    var bits: u64 = 0;
    for (left, right) |l, r| bits |= l ^ r;
    return bits == 0;
}

//
// Adds the first `count` limbs of two numbers, returning the sum and the carry out.
//
pub fn add_limbs(left: Limbs, right: Limbs, count: usize) struct { Limbs, u64 } {
    var sum = zero;
    var carry: u64 = 0;
    for (0..count) |index| {
        const total = @as(u128, left[index]) + right[index] + carry;
        sum[index] = @truncate(total);
        carry = @truncate(total >> 64);
    }
    return .{ sum, carry };
}

//
// Subtracts the first `count` limbs of `right` from `left`, returning the difference and the
// borrow out.
//
pub fn sub_limbs(left: Limbs, right: Limbs, count: usize) struct { Limbs, u64 } {
    var difference = zero;
    var borrow: u64 = 0;
    for (0..count) |index| {
        const total = @as(u128, left[index]) -% right[index] -% borrow;
        difference[index] = @truncate(total);
        borrow = @intCast((total >> 64) & 1);
    }
    return .{ difference, borrow };
}

//
// Returns `when_set` when `mask` is all ones and `when_clear` when it is 0, without branching.
//
pub fn select(mask: u64, when_set: Limbs, when_clear: Limbs) Limbs {
    assert(mask == 0 or mask == ~@as(u64, 0));
    var made = zero;
    for (&made, when_set, when_clear) |*limb, set, clear| {
        limb.* = (set & mask) | (clear & ~mask);
    }
    return made;
}

//
// Swaps two numbers when `mask` is all ones, without branching.
//
pub fn swap(mask: u64, left: *Limbs, right: *Limbs) void {
    assert(mask == 0 or mask == ~@as(u64, 0));
    for (left, right) |*l, *r| {
        const change = (l.* ^ r.*) & mask;
        l.* ^= change;
        r.* ^= change;
    }
}

//
// Shifts `number` right by `shift` bits, under 64.
//
pub fn shift_right(number: Limbs, shift: u6) Limbs {
    if (shift == 0) {
        return number;
    }
    var made = zero;
    for (0..max_limbs) |index| {
        made[index] = number[index] >> shift;
        if (index + 1 < max_limbs) {
            made[index] |= number[index + 1] << @intCast(@as(u7, 64) - shift);
        }
    }
    return made;
}

//
// The mask of all ones for a set bit and 0 for a clear one.
//
pub fn mask_of(bit: u64) u64 {
    assert(bit <= 1);
    return 0 -% bit;
}

// THE PRIME FIELD

//
// Adds two elements modulo p.
//
pub fn fp_add(group: *const Group, left: Limbs, right: Limbs) Limbs {
    const sum, const carry = add_limbs(left, right, group.limbs);
    const reduced, const borrow = sub_limbs(sum, group.p, group.limbs);
    return select(mask_of(carry | (1 - borrow)), reduced, sum);
}

//
// Subtracts `right` from `left` modulo p.
//
pub fn fp_sub(group: *const Group, left: Limbs, right: Limbs) Limbs {
    const difference, const borrow = sub_limbs(left, right, group.limbs);
    const wrapped, _ = add_limbs(difference, group.p, group.limbs);
    return select(mask_of(borrow), wrapped, difference);
}

//
// Multiplies two elements in Montgomery form, giving left * right / R modulo p, by the CIOS
// method.
//
pub fn fp_mul(group: *const Group, left: Limbs, right: Limbs) Limbs {
    const count = group.limbs;
    var work: [max_limbs + 2]u64 = @splat(0);
    for (0..count) |i| {
        var carry: u64 = 0;
        for (0..count) |j| {
            const total = @as(u128, work[j]) + @as(u128, left[j]) * right[i] + carry;
            work[j] = @truncate(total);
            carry = @truncate(total >> 64);
        }
        const top = @as(u128, work[count]) + carry;
        work[count] = @truncate(top);
        work[count + 1] = @truncate(top >> 64);
        const factor = work[0] *% group.p_inv;
        var total = @as(u128, work[0]) + @as(u128, factor) * group.p[0];
        carry = @truncate(total >> 64);
        for (1..count) |j| {
            total = @as(u128, work[j]) + @as(u128, factor) * group.p[j] + carry;
            work[j - 1] = @truncate(total);
            carry = @truncate(total >> 64);
        }
        total = @as(u128, work[count]) + carry;
        work[count - 1] = @truncate(total);
        work[count] = work[count + 1] + @as(u64, @truncate(total >> 64));
    }
    var result = zero;
    @memcpy(result[0..count], work[0..count]);
    const reduced, const borrow = sub_limbs(result, group.p, count);
    return select(mask_of(@intFromBool(work[count] != 0) | (1 - borrow)), reduced, result);
}

//
// Squares an element in Montgomery form.
//
pub fn fp_sqr(group: *const Group, value: Limbs) Limbs {
    return fp_mul(group, value, value);
}

//
// Puts a number below p into Montgomery form.
//
pub fn fp_to(group: *const Group, value: Limbs) Limbs {
    assert(compare(value, group.p) == .lt);
    return fp_mul(group, value, group.r2);
}

//
// Takes an element out of Montgomery form.
//
pub fn fp_from(group: *const Group, value: Limbs) Limbs {
    return fp_mul(group, value, unit);
}

//
// Raises an element in Montgomery form to a public exponent.
//
pub fn fp_pow(group: *const Group, base: Limbs, exponent: Limbs) Limbs {
    var result = group.one;
    var bit = bit_length(exponent);
    while (bit > 0) {
        bit -= 1;
        result = fp_sqr(group, result);
        if (test_bit(exponent, bit) == 1) {
            result = fp_mul(group, result, base);
        }
    }
    return result;
}

//
// The inverse of a nonzero element in Montgomery form, by Fermat's little theorem.
//
pub fn fp_inv(group: *const Group, value: Limbs) Limbs {
    const exponent, _ = sub_limbs(group.p, from_bytes(&[_]u8{2}), group.limbs);
    return fp_pow(group, value, exponent);
}

//
// A square root of an element in Montgomery form, or null when it has none, as BN_mod_sqrt finds
// one: by one exponentiation when p is 3 modulo 4, and otherwise by Tonelli and Shanks. Its
// input is a public point's, so it may take variable time.
//
pub fn fp_sqrt(group: *const Group, value: Limbs) ?Limbs {
    if (is_zero(value)) {
        return zero;
    }
    const count = group.limbs;
    var root: Limbs = undefined;
    if (group.p[0] & 3 == 3) {
        const plus_one, _ = add_limbs(group.p, unit, count);
        root = fp_pow(group, value, shift_right(plus_one, 2));
    } else {
        // p - 1 = q * 2^s with q odd.
        var q, _ = sub_limbs(group.p, unit, count);
        var s: usize = 0;
        while (test_bit(q, 0) == 0) {
            q = shift_right(q, 1);
            s += 1;
        }
        const half, _ = sub_limbs(group.p, unit, count);
        const legendre_exponent = shift_right(half, 1);
        const minus_one = fp_sub(group, zero, group.one);
        var candidate: u8 = 2;
        var non_residue = fp_to(group, from_bytes(&[_]u8{candidate}));
        while (!equal(fp_pow(group, non_residue, legendre_exponent), minus_one)) {
            candidate += 1;
            non_residue = fp_to(group, from_bytes(&[_]u8{candidate}));
        }
        var m = s;
        var c = fp_pow(group, non_residue, q);
        var t = fp_pow(group, value, q);
        const q_plus_one, _ = add_limbs(q, unit, count);
        root = fp_pow(group, value, shift_right(q_plus_one, 1));
        while (!equal(t, group.one)) {
            var i: usize = 0;
            var power = t;
            while (!equal(power, group.one)) {
                power = fp_sqr(group, power);
                i += 1;
                if (i == m) {
                    return null;
                }
            }
            var b = c;
            for (0..m - i - 1) |_| b = fp_sqr(group, b);
            m = i;
            c = fp_sqr(group, b);
            t = fp_mul(group, t, c);
            root = fp_mul(group, root, b);
        }
    }
    if (!equal(fp_sqr(group, root), value)) {
        return null;
    }
    return root;
}

// THE BINARY FIELD

//
// Multiplies two binary polynomials of the field and reduces the product by the field's
// polynomial, without branching on their bits.
//
pub fn f2_mul(group: *const Group, left: Limbs, right: Limbs) Limbs {
    const count = group.limbs;
    var product: [2 * max_limbs + 1]u64 = @splat(0);
    for (0..64) |shift| {
        var shifted: [max_limbs + 1]u64 = @splat(0);
        for (0..count) |index| {
            shifted[index] |= right[index] << @intCast(shift);
            if (shift != 0) {
                shifted[index + 1] |= right[index] >> @intCast(64 - shift);
            }
        }
        for (0..count) |index| {
            const mask = mask_of((left[index] >> @intCast(shift)) & 1);
            for (0..count + 1) |place| {
                product[index + place] ^= shifted[place] & mask;
            }
        }
    }
    return f2_reduce(group, &product);
}

//
// Reduces a product of up to twice the field's degree by the field's polynomial, as
// BN_GF2m_mod_arr does, a word at a time by each of the polynomial's terms. Every curve's
// polynomial has its second term at least 64 below its degree, which init checks, so each word
// is reduced in one pass and the work does not depend on the product's bits.
//
pub fn f2_reduce(group: *const Group, product: *[2 * max_limbs + 1]u64) Limbs {
    const degree = group.degree;
    const top_word = degree / 64;
    const top_bits: u6 = @intCast(degree % 64);
    const terms = group.terms[1..group.term_count];
    var word = 2 * group.limbs - 1;
    while (word > top_word) : (word -= 1) {
        const value = product[word];
        product[word] = 0;
        // The polynomial's terms below the degree, and its t^0 term, last.
        for (terms) |term| {
            const distance = degree - term;
            const shift: u6 = @intCast(distance % 64);
            const place = word - distance / 64;
            product[place] ^= value >> shift;
            if (shift != 0) {
                product[place - 1] ^= value << @intCast(@as(u7, 64) - shift);
            }
        }
    }
    // The bits of the top word at and above the degree.
    const value = product[top_word] >> top_bits;
    if (top_bits != 0) {
        product[top_word] &= (@as(u64, 1) << top_bits) - 1;
    } else {
        product[top_word] = 0;
    }
    for (terms) |term| {
        const place = term / 64;
        const shift: u6 = @intCast(term % 64);
        product[place] ^= value << shift;
        if (shift != 0) {
            product[place + 1] ^= value >> @intCast(@as(u7, 64) - shift);
        }
    }
    var result = zero;
    @memcpy(result[0..group.limbs], product[0..group.limbs]);
    assert(bit_length(result) <= degree);
    return result;
}

//
// Spreads the 32 bits of `value` to the even bits of a 64-bit word, which squares them as a
// binary polynomial, by masks rather than a table, so it does not depend on their values.
//
pub fn spread_bits(value: u32) u64 {
    var x: u64 = value;
    x = (x | (x << 16)) & 0x0000ffff0000ffff;
    x = (x | (x << 8)) & 0x00ff00ff00ff00ff;
    x = (x | (x << 4)) & 0x0f0f0f0f0f0f0f0f;
    x = (x | (x << 2)) & 0x3333333333333333;
    x = (x | (x << 1)) & 0x5555555555555555;
    return x;
}

//
// Adds two binary field elements, which is their exclusive or.
//
pub fn f2_add(left: Limbs, right: Limbs) Limbs {
    var made = zero;
    for (&made, left, right) |*limb, l, r| limb.* = l ^ r;
    return made;
}

//
// Squares a binary field element.
//
pub fn f2_sqr(group: *const Group, value: Limbs) Limbs {
    var product: [2 * max_limbs + 1]u64 = @splat(0);
    for (0..group.limbs) |index| {
        product[2 * index] = spread_bits(@truncate(value[index]));
        product[2 * index + 1] = spread_bits(@truncate(value[index] >> 32));
    }
    return f2_reduce(group, &product);
}

//
// The inverse of a nonzero binary field element, value^(2^m - 2).
//
pub fn f2_inv(group: *const Group, value: Limbs) Limbs {
    var power = value;
    for (0..group.degree - 2) |_| {
        power = f2_mul(group, f2_sqr(group, power), value);
    }
    return f2_sqr(group, power);
}

//
// The square root of a binary field element, value^(2^(m-1)), which every element has.
//
pub fn f2_sqrt(group: *const Group, value: Limbs) Limbs {
    var root = value;
    for (0..group.degree - 1) |_| root = f2_sqr(group, root);
    return root;
}

//
// A solution z of z^2 + z = beta, or null when there is none, as BN_GF2m_mod_solve_quad finds
// one, by IEEE 1363's method with theta the first power of the field's generator whose trace is
// 1. Either of the two solutions serves, since the caller picks between z and z + 1 by its low
// bit.
//
pub fn f2_solve_quad(group: *const Group, beta: Limbs) ?Limbs {
    if (is_zero(beta)) {
        return zero;
    }
    var power: usize = 0;
    while (power < group.degree) : (power += 1) {
        var theta = zero;
        theta[power / 64] = @as(u64, 1) << @intCast(power % 64);
        var z = zero;
        var w = theta;
        for (1..group.degree) |_| {
            const w_squared = f2_sqr(group, w);
            z = f2_add(f2_sqr(group, z), f2_mul(group, w_squared, beta));
            w = f2_add(w_squared, theta);
        }
        if (is_zero(w)) {
            continue;
        }
        if (!equal(f2_add(f2_sqr(group, z), z), beta)) {
            return null;
        }
        return z;
    }
    unreachable;
}

// GROUPS

//
// Sets `curve` up for arithmetic.
//
pub fn init(curve: *const curves.Curve) Group {
    const p = from_bytes(curve.p);
    const p_bits = bit_length(p);
    const n = from_bytes(curve.n);
    var group: Group = .{
        .curve = curve,
        .limbs = undefined,
        .degree = undefined,
        .field_len = undefined,
        .p = p,
        .a = from_bytes(curve.a),
        .b = from_bytes(curve.b),
        .gx = from_bytes(curve.gx),
        .gy = from_bytes(curve.gy),
        .n = n,
        .n_bits = bit_length(n),
    };
    switch (curve.field) {
        .prime => {
            group.degree = p_bits;
            group.limbs = (p_bits + 63) / 64;
            var inverse: u64 = 1;
            for (0..6) |_| inverse *%= 2 -% p[0] *% inverse;
            assert(inverse *% p[0] == 1);
            group.p_inv = 0 -% inverse;
            var power = unit;
            for (0..group.limbs * 64) |_| power = fp_add(&group, power, power);
            group.one = power;
            for (0..group.limbs * 64) |_| power = fp_add(&group, power, power);
            group.r2 = power;
            group.a = fp_to(&group, group.a);
            group.b = fp_to(&group, group.b);
            group.gx = fp_to(&group, group.gx);
            group.gy = fp_to(&group, group.gy);
        },
        .binary => {
            group.degree = p_bits - 1;
            group.limbs = (p_bits + 63) / 64;
            var bit = p_bits;
            while (bit > 0) {
                bit -= 1;
                if (test_bit(p, bit) == 1) {
                    group.terms[group.term_count] = bit;
                    group.term_count += 1;
                }
            }
            assert(group.term_count == 3 or group.term_count == 5);
            assert(group.terms[group.term_count - 1] == 0);
            assert(group.terms[1] + 64 <= group.degree);
        },
    }
    group.field_len = (group.degree + 7) / 8;
    assert(group.limbs <= max_limbs);
    return group;
}

//
// The group's base point.
//
pub fn generator(group: *const Group) Point {
    return .{ .x = group.gx, .y = group.gy };
}

//
// Returns whether an affine point satisfies the curve's equation: y^2 = x^3 + ax + b over a
// prime field, y^2 + xy = x^3 + ax^2 + b over a binary one. The point at infinity is on every
// curve.
//
pub fn is_on_curve(group: *const Group, point: Point) bool {
    if (point.infinity) {
        return true;
    }
    switch (group.curve.field) {
        .prime => {
            const left = fp_sqr(group, point.y);
            const x_squared = fp_sqr(group, point.x);
            var right = fp_mul(group, fp_add(group, x_squared, group.a), point.x);
            right = fp_add(group, right, group.b);
            return equal(left, right);
        },
        .binary => {
            const left = f2_add(f2_sqr(group, point.y), f2_mul(group, point.x, point.y));
            const x_squared = f2_sqr(group, point.x);
            const right = f2_add(f2_mul(group, f2_add(point.x, group.a), x_squared), group.b);
            return equal(left, right);
        },
    }
}

// SCALAR MULTIPLICATION

//
// A prime field point in Jacobian coordinates (X / Z^2, Y / Z^3), in Montgomery form; Z = 0 is
// the point at infinity.
//
pub const Jacobian = struct {
    x: Limbs,
    y: Limbs,
    z: Limbs,
};

//
// Doubles a Jacobian point on a curve with any a.
//
pub fn jacobian_double(group: *const Group, point: Jacobian) Jacobian {
    if (is_zero(point.z) or is_zero(point.y)) {
        return .{ .x = group.one, .y = group.one, .z = zero };
    }
    const xx = fp_sqr(group, point.x);
    const yy = fp_sqr(group, point.y);
    const yyyy = fp_sqr(group, yy);
    const zz = fp_sqr(group, point.z);
    const xyy = fp_mul(group, point.x, yy);
    const s = fp_add(group, fp_add(group, xyy, xyy), fp_add(group, xyy, xyy));
    const m = fp_add(group, fp_add(group, fp_add(group, xx, xx), xx), fp_mul(group, group.a, fp_sqr(group, zz)));
    const x3 = fp_sub(group, fp_sqr(group, m), fp_add(group, s, s));
    const yyyy2 = fp_add(group, yyyy, yyyy);
    const yyyy8 = fp_add(group, fp_add(group, yyyy2, yyyy2), fp_add(group, yyyy2, yyyy2));
    const y3 = fp_sub(group, fp_mul(group, m, fp_sub(group, s, x3)), yyyy8);
    const yz = fp_mul(group, point.y, point.z);
    return .{ .x = x3, .y = y3, .z = fp_add(group, yz, yz) };
}

//
// Adds two Jacobian points.
//
pub fn jacobian_add(group: *const Group, left: Jacobian, right: Jacobian) Jacobian {
    if (is_zero(left.z)) return right;
    if (is_zero(right.z)) return left;
    const z1z1 = fp_sqr(group, left.z);
    const z2z2 = fp_sqr(group, right.z);
    const u_1 = fp_mul(group, left.x, z2z2);
    const u_2 = fp_mul(group, right.x, z1z1);
    const s_1 = fp_mul(group, fp_mul(group, left.y, right.z), z2z2);
    const s_2 = fp_mul(group, fp_mul(group, right.y, left.z), z1z1);
    if (equal(u_1, u_2)) {
        if (equal(s_1, s_2)) {
            return jacobian_double(group, left);
        }
        return .{ .x = group.one, .y = group.one, .z = zero };
    }
    const h = fp_sub(group, u_2, u_1);
    const r = fp_sub(group, s_2, s_1);
    const hh = fp_sqr(group, h);
    const hhh = fp_mul(group, h, hh);
    const v = fp_mul(group, u_1, hh);
    const x3 = fp_sub(group, fp_sub(group, fp_sqr(group, r), hhh), fp_add(group, v, v));
    const y3 = fp_sub(group, fp_mul(group, r, fp_sub(group, v, x3)), fp_mul(group, s_1, hhh));
    const z3 = fp_mul(group, fp_mul(group, left.z, right.z), h);
    return .{ .x = x3, .y = y3, .z = z3 };
}

//
// Multiplies `point` by the first `bits` bits of `scalar` with a Montgomery ladder over a prime
// field.
//
pub fn prime_ladder(group: *const Group, scalar: Limbs, bits: usize, point: Point) Point {
    if (point.infinity) {
        return .{ .infinity = true };
    }
    var low: Jacobian = .{ .x = group.one, .y = group.one, .z = zero };
    var high: Jacobian = .{ .x = point.x, .y = point.y, .z = group.one };
    var bit = bits;
    while (bit > 0) {
        bit -= 1;
        const mask = mask_of(test_bit(scalar, bit));
        swap_jacobian(mask, &low, &high);
        high = jacobian_add(group, low, high);
        low = jacobian_double(group, low);
        swap_jacobian(mask, &low, &high);
    }
    if (is_zero(low.z)) {
        return .{ .infinity = true };
    }
    const z_inverse = fp_inv(group, low.z);
    const z_inverse_squared = fp_sqr(group, z_inverse);
    return .{
        .x = fp_mul(group, low.x, z_inverse_squared),
        .y = fp_mul(group, low.y, fp_mul(group, z_inverse_squared, z_inverse)),
    };
}

//
// Swaps two Jacobian points when `mask` is all ones.
//
pub fn swap_jacobian(mask: u64, left: *Jacobian, right: *Jacobian) void {
    swap(mask, &left.x, &right.x);
    swap(mask, &left.y, &right.y);
    swap(mask, &left.z, &right.z);
}

//
// Multiplies `point` by the first `bits` bits of `scalar` with López and Dahab's x-only
// Montgomery ladder over a binary field, then recovers y, as OpenSSL's GF(2^m) ladder does.
//
pub fn binary_ladder(group: *const Group, scalar: Limbs, bits: usize, point: Point) Point {
    if (point.infinity) {
        return .{ .infinity = true };
    }
    // A point with x = 0 has order 2.
    if (is_zero(point.x)) {
        if (bits > 0 and test_bit(scalar, 0) == 1) return point;
        return .{ .infinity = true };
    }
    const x = point.x;
    var x1 = unit;
    var z1 = zero;
    var x2 = x;
    var z2 = unit;
    var bit = bits;
    while (bit > 0) {
        bit -= 1;
        const mask = mask_of(test_bit(scalar, bit));
        swap(mask, &x1, &x2);
        swap(mask, &z1, &z2);
        // (x2, z2) = (x1, z1) + (x2, z2), whose difference is the point.
        const t1 = f2_mul(group, x1, z2);
        const t2 = f2_mul(group, x2, z1);
        z2 = f2_sqr(group, f2_add(t1, t2));
        x2 = f2_add(f2_mul(group, x, z2), f2_mul(group, t1, t2));
        // (x1, z1) = 2 (x1, z1).
        const xx = f2_sqr(group, x1);
        const zz = f2_sqr(group, z1);
        x1 = f2_add(f2_sqr(group, xx), f2_mul(group, group.b, f2_sqr(group, zz)));
        z1 = f2_mul(group, xx, zz);
        swap(mask, &x1, &x2);
        swap(mask, &z1, &z2);
    }
    if (is_zero(z1)) {
        return .{ .infinity = true };
    }
    if (is_zero(z2)) {
        return .{ .x = x, .y = f2_add(x, point.y) };
    }
    const affine1 = f2_mul(group, x1, f2_inv(group, z1));
    const affine2 = f2_mul(group, x2, f2_inv(group, z2));
    const sum1 = f2_add(affine1, x);
    const sum2 = f2_add(affine2, x);
    const inner = f2_add(f2_add(f2_mul(group, sum1, sum2), f2_sqr(group, x)), point.y);
    const y = f2_add(f2_mul(group, f2_mul(group, sum1, inner), f2_inv(group, x)), point.y);
    return .{ .x = affine1, .y = y };
}

//
// Multiplies `point` by a public `scalar`.
//
pub fn multiply(group: *const Group, scalar: Limbs, point: Point) Point {
    const bits = bit_length(scalar);
    return switch (group.curve.field) {
        .prime => prime_ladder(group, scalar, bits, point),
        .binary => binary_ladder(group, scalar, bits, point),
    };
}

//
// Multiplies a point of order n by a secret scalar below n. As OpenSSL's ec_scalar_mul_ladder
// does, the scalar has n added once or twice so that it always has one bit more than n, and the
// ladder always takes that many steps.
//
pub fn multiply_secret(group: *const Group, scalar: Limbs, point: Point) Point {
    assert(compare(scalar, group.n) == .lt);
    const once, _ = add_limbs(scalar, group.n, max_limbs);
    const twice, _ = add_limbs(once, group.n, max_limbs);
    const short = mask_of(@intFromBool(bit_length(once) <= group.n_bits));
    const padded = select(short, twice, once);
    const bits = group.n_bits + 1;
    assert(bit_length(padded) == bits);
    return switch (group.curve.field) {
        .prime => prime_ladder(group, padded, bits, point),
        .binary => binary_ladder(group, padded, bits, point),
    };
}

//
// Returns whether a public key passes EVP_PKEY_public_check: not the point at infinity, on the
// curve, and, for a curve whose cofactor is not 1, of order n. Its coordinates are already in
// range, since decode refuses any that are not.
//
pub fn check_public(group: *const Group, point: Point) bool {
    if (point.infinity or !is_on_curve(group, point)) {
        return false;
    }
    if (group.curve.cofactor == 1) {
        return true;
    }
    return multiply(group, group.n, point).infinity;
}

//
// Returns whether `scalar` is a valid private key, in [1, n - 1].
//
pub fn is_private_key(group: *const Group, scalar: Limbs) bool {
    return !is_zero(scalar) and compare(scalar, group.n) == .lt;
}

//
// Makes a random private key, in [1, n - 1] as EC_KEY's generation picks one, or [1, n - 2] for
// SM2, by drawing numbers of n's bits until one falls in range.
//
pub fn random_private_key(group: *const Group, fill: *const fn (buffer: []u8) void) Limbs {
    const length = (group.n_bits + 7) / 8;
    var buffer: [max_limbs * 8]u8 = undefined;
    var limit = group.n;
    if (std.mem.eql(u8, group.curve.name, "SM2")) {
        limit, _ = sub_limbs(limit, unit, max_limbs);
    }
    while (true) {
        fill(buffer[0..length]);
        const extra = length * 8 - group.n_bits;
        buffer[0] &= @as(u8, 0xff) >> @intCast(extra);
        const candidate = from_bytes(buffer[0..length]);
        if (!is_zero(candidate) and compare(candidate, limit) == .lt) {
            std.crypto.secureZero(u8, &buffer);
            return candidate;
        }
    }
}

// ENCODINGS

//
// Why a point's octets were refused, EC_R_INVALID_ENCODING and its relatives.
//
pub const DecodeError = error{InvalidPoint};

//
// The bytes an encoding takes, EC_POINT_point2oct's length.
//
pub fn encoded_length(group: *const Group, point: Point, form: Form) usize {
    if (point.infinity) {
        return 1;
    }
    return switch (form) {
        .compressed => 1 + group.field_len,
        .uncompressed, .hybrid => 1 + 2 * group.field_len,
    };
}

//
// Encodes a point as EC_POINT_point2oct does into `out`, which is encoded_length long: a single
// 0 for the point at infinity, else the form's octet, with y's bit for the compressed and hybrid
// forms, then x and, but for the compressed form, y.
//
pub fn encode(group: *const Group, point: Point, form: Form, out: []u8) void {
    assert(out.len == encoded_length(group, point, form));
    if (point.infinity) {
        out[0] = 0;
        return;
    }
    const field_len = group.field_len;
    var x = point.x;
    var y = point.y;
    var y_bit: u8 = 0;
    switch (group.curve.field) {
        .prime => {
            x = fp_from(group, x);
            y = fp_from(group, y);
            y_bit = @intCast(y[0] & 1);
        },
        .binary => {
            if (!is_zero(x)) {
                const quotient = f2_mul(group, y, f2_inv(group, x));
                y_bit = @intCast(quotient[0] & 1);
            }
        },
    }
    out[0] = @intFromEnum(form);
    if (form != .uncompressed) {
        out[0] += y_bit;
    }
    to_bytes(x, out[1 .. 1 + field_len]);
    if (form != .compressed) {
        to_bytes(y, out[1 + field_len .. 1 + 2 * field_len]);
    }
}

//
// Decodes a point as EC_POINT_oct2point does, refusing what it refuses: an empty buffer, an
// unknown form octet, a y bit on the uncompressed form, a length that does not fit the form, a
// coordinate out of range, an x with no point, a hybrid y bit that does not match y, and a point
// not on the curve.
//
pub fn decode(group: *const Group, bytes: []const u8) DecodeError!Point {
    if (bytes.len == 0) {
        return error.InvalidPoint;
    }
    const y_bit: u1 = @truncate(bytes[0]);
    const form = bytes[0] & ~@as(u8, 1);
    if (form != 0 and form != 2 and form != 4 and form != 6) {
        return error.InvalidPoint;
    }
    if ((form == 0 or form == 4) and y_bit == 1) {
        return error.InvalidPoint;
    }
    if (form == 0) {
        if (bytes.len != 1) return error.InvalidPoint;
        return .{ .infinity = true };
    }
    const field_len = group.field_len;
    const expected: usize = if (form == 2) 1 + field_len else 1 + 2 * field_len;
    if (bytes.len != expected) {
        return error.InvalidPoint;
    }
    const x = from_bytes(bytes[1 .. 1 + field_len]);
    const y: ?Limbs = if (form == 2) null else from_bytes(bytes[1 + field_len ..]);
    return switch (group.curve.field) {
        .prime => decode_prime(group, x, y, y_bit, form),
        .binary => decode_binary(group, x, y, y_bit, form),
    };
}

//
// The prime field half of decode, ossl_ec_GFp_simple_oct2point and its compressed coordinates.
//
pub fn decode_prime(group: *const Group, raw_x: Limbs, raw_y: ?Limbs, y_bit: u1, form: u8) DecodeError!Point {
    if (compare(raw_x, group.p) != .lt) {
        return error.InvalidPoint;
    }
    const x = fp_to(group, raw_x);
    var y: Limbs = undefined;
    if (raw_y) |given| {
        if (compare(given, group.p) != .lt) {
            return error.InvalidPoint;
        }
        if (form == 6 and y_bit != @as(u1, @truncate(given[0]))) {
            return error.InvalidPoint;
        }
        y = fp_to(group, given);
    } else {
        const x_squared = fp_sqr(group, x);
        const right = fp_add(group, fp_mul(group, fp_add(group, x_squared, group.a), x), group.b);
        y = fp_sqrt(group, right) orelse return error.InvalidPoint;
        const plain = fp_from(group, y);
        if (@as(u1, @truncate(plain[0])) != y_bit) {
            if (is_zero(plain)) return error.InvalidPoint;
            y = fp_sub(group, zero, y);
        }
    }
    const point: Point = .{ .x = x, .y = y };
    if (!is_on_curve(group, point)) {
        return error.InvalidPoint;
    }
    return point;
}

//
// The binary field half of decode, ossl_ec_GF2m_simple_oct2point and its compressed
// coordinates.
//
pub fn decode_binary(group: *const Group, x: Limbs, raw_y: ?Limbs, y_bit: u1, form: u8) DecodeError!Point {
    if (bit_length(x) > group.degree) {
        return error.InvalidPoint;
    }
    var y: Limbs = undefined;
    if (raw_y) |given| {
        if (bit_length(given) > group.degree) {
            return error.InvalidPoint;
        }
        if (form == 6) {
            if (is_zero(x)) {
                if (y_bit != 0) return error.InvalidPoint;
            } else {
                const quotient = f2_mul(group, given, f2_inv(group, x));
                if (@as(u1, @truncate(quotient[0])) != y_bit) return error.InvalidPoint;
            }
        }
        y = given;
    } else if (is_zero(x)) {
        y = f2_sqrt(group, group.b);
    } else {
        const x_squared = f2_sqr(group, x);
        const beta = f2_add(f2_add(f2_mul(group, group.b, f2_inv(group, x_squared)), group.a), x);
        const z = f2_solve_quad(group, beta) orelse return error.InvalidPoint;
        y = f2_mul(group, x, z);
        if (@as(u1, @truncate(z[0])) != y_bit) {
            y = f2_add(y, x);
        }
    }
    const point: Point = .{ .x = x, .y = y };
    if (!is_on_curve(group, point)) {
        return error.InvalidPoint;
    }
    return point;
}

//
// Finds a curve by its short name, or null when no curve has that name.
//
pub fn find_curve(name: []const u8) ?*const curves.Curve {
    for (&curves.curves) |*curve| {
        if (std.mem.eql(u8, curve.name, name)) return curve;
    }
    return null;
}

//
// Returns whether `name` is the short name of some OpenSSL object, as OBJ_sn2nid finds it.
//
pub fn is_object_name(name: []const u8) bool {
    var low: usize = 0;
    var high: usize = curves.short_names.len;
    while (low < high) {
        const middle = (low + high) / 2;
        switch (std.mem.order(u8, curves.short_names[middle], name)) {
            .eq => return true,
            .lt => low = middle + 1,
            .gt => high = middle,
        }
    }
    return false;
}

test {
    _ = @import("node-crypto-ec.test.zig");
}
