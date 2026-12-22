//
// Provides the arbitrary-size integer work node:crypto's prime functions need:
// a probable-prime test and a random prime generator, as OpenSSL's
// BN_check_prime and BN_generate_prime_ex do for node's checkPrime and
// generatePrime (deps/ncrypto's BignumPointer::isPrime and
// BignumPointer::generate). Numbers come in and go out as unsigned big-endian
// bytes, the form node's C++ hands OpenSSL. The arithmetic is
// std.math.big.int's; the file imports only the Zig standard library and no
// part of the jsn runtime, and it allocates only through the allocator a
// caller passes in. Random bytes come from a function the caller passes, so
// the runtime supplies the platform's random source. docs/crypto.md explains
// how the prime functions are built.
//

const std = @import("std");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const Managed = std.math.big.int.Managed;

//
// The errors the prime functions give: OpenSSL's "bits too small" for a size
// it refuses, its "div by zero" for an `add` of zero, and running out of
// memory.
//
pub const Error = error{ BitsTooSmall, DivByZero, OutOfMemory };

//
// A function that fills its buffer with random bytes, the source every
// random number here draws from.
//
pub const Fill = *const fn (buffer: []u8) void;

//
// How many small primes OpenSSL's bn_prime.c keeps for trial division,
// NUMPRIMES there.
//
pub const prime_count = 2048;

//
// The first prime_count primes, from 2, which OpenSSL keeps as its primes
// table for trial division. Worked out at compile time with a sieve.
//
pub const small_primes: [prime_count]u16 = blk: {
    @setEvalBranchQuota(10_000_000);
    const limit = 17_864;
    var composite = [_]bool{false} ** limit;
    var made: [prime_count]u16 = undefined;
    var count: usize = 0;
    var candidate: usize = 2;
    while (count < prime_count) : (candidate += 1) {
        if (composite[candidate]) {
            continue;
        }
        made[count] = candidate;
        count += 1;
        var multiple = candidate * candidate;
        while (multiple < limit) : (multiple += candidate) {
            composite[multiple] = true;
        }
    }
    break :blk made;
};

//
// The number of Miller-Rabin rounds OpenSSL 3 runs for a number of `bits`
// bits when no count is asked for, bn_mr_min_checks there: 128 above 2048
// bits, 64 otherwise.
//
pub fn minimum_checks(bits: usize) u32 {
    if (bits > 2048) {
        return 128;
    }
    return 64;
}

//
// How many small primes OpenSSL tries as divisors for a number of `bits`
// bits, calc_trial_divisions in bn_prime.c.
//
pub fn trial_divisions(bits: usize) usize {
    if (bits <= 512) {
        return 64;
    }
    if (bits <= 1024) {
        return 128;
    }
    if (bits <= 2048) {
        return 384;
    }
    if (bits <= 4096) {
        return 1024;
    }
    return prime_count;
}

//
// Reads the unsigned big-endian `bytes` into a new number.
//
pub fn from_bytes(gpa: Allocator, bytes: []const u8) Allocator.Error!Managed {
    var made = try Managed.init(gpa);
    errdefer made.deinit();
    for (bytes) |byte| {
        try made.shiftLeft(&made, 8);
        try made.addScalar(&made, byte);
    }
    assert(made.isPositive());
    return made;
}

//
// Returns `number` as unsigned big-endian bytes, as few as hold it (one zero
// byte for zero is not written: zero gives no bytes), as OpenSSL's
// BN_bn2bin does. The caller frees the slice.
//
pub fn to_bytes(gpa: Allocator, number: *const Managed) Allocator.Error![]u8 {
    assert(number.isPositive());
    const length = (number.bitCountAbs() + 7) / 8;
    const made = try gpa.alloc(u8, length);
    errdefer gpa.free(made);
    var rest = try number.clone();
    defer rest.deinit();
    var index = length;
    while (index > 0) {
        index -= 1;
        const low: u8 = @truncate(rest.limbs[0]);
        made[index] = if (rest.eqlZero()) 0 else low;
        try rest.shiftRight(&rest, 8);
    }
    assert(rest.eqlZero());
    return made;
}

//
// Returns `number` modulo the small `divisor`.
//
pub fn mod_small(number: *const Managed, divisor: u32) u32 {
    assert(divisor > 0);
    assert(number.isPositive());
    var remainder: u64 = 0;
    const limbs = number.limbs[0..number.len()];
    var index = limbs.len;
    const Limb = std.math.big.Limb;
    while (index > 0) {
        index -= 1;
        const limb: Limb = limbs[index];
        var shift: usize = @bitSizeOf(Limb);
        while (shift > 0) {
            shift -= 32;
            const part: u64 = @as(u32, @truncate(limb >> @intCast(shift)));
            remainder = ((remainder << 32) | part) % divisor;
        }
    }
    assert(remainder < divisor);
    return @intCast(remainder);
}

//
// Sets `result` to `base` raised to `exponent` modulo `modulus`, by
// left-to-right square and multiply.
//
pub fn mod_pow(
    gpa: Allocator,
    result: *Managed,
    base: *const Managed,
    exponent: *const Managed,
    modulus: *const Managed,
) Allocator.Error!void {
    assert(!modulus.eqlZero());
    var quotient = try Managed.init(gpa);
    defer quotient.deinit();
    var product = try Managed.init(gpa);
    defer product.deinit();
    var reduced = try Managed.init(gpa);
    defer reduced.deinit();
    try quotient.divFloor(&reduced, base, modulus);
    try result.set(1);
    var bit = exponent.bitCountAbs();
    while (bit > 0) {
        bit -= 1;
        try product.mul(result, result);
        try quotient.divFloor(result, &product, modulus);
        if (test_bit(exponent, bit)) {
            try product.mul(result, &reduced);
            try quotient.divFloor(result, &product, modulus);
        }
    }
    assert(result.order(modulus.*) == .lt);
}

//
// Returns whether bit `bit` of the non-negative `number` is set.
//
pub fn test_bit(number: *const Managed, bit: usize) bool {
    const Limb = std.math.big.Limb;
    const limb_index = bit / @bitSizeOf(Limb);
    if (limb_index >= number.len()) {
        return false;
    }
    const shift: std.math.Log2Int(Limb) = @intCast(bit % @bitSizeOf(Limb));
    return (number.limbs[limb_index] >> shift) & 1 == 1;
}

//
// Sets `result` to a random number below `bound`, at least `low`, drawn
// without bias by rejection.
//
pub fn random_range(
    gpa: Allocator,
    result: *Managed,
    low: u32,
    bound: *const Managed,
    fill: Fill,
) Allocator.Error!void {
    assert(bound.toConst().orderAgainstScalar(low) == .gt);
    const bits = bound.bitCountAbs();
    const length = (bits + 7) / 8;
    const bytes = try gpa.alloc(u8, length);
    defer gpa.free(bytes);
    const extra: u3 = @intCast((length * 8 - bits) % 8);
    while (true) {
        fill(bytes);
        bytes[0] &= @as(u8, 0xff) >> extra;
        var candidate = try from_bytes(gpa, bytes);
        defer candidate.deinit();
        if (candidate.order(bound.*) == .lt and candidate.toConst().orderAgainstScalar(low) != .lt) {
            try result.copy(candidate.toConst());
            return;
        }
    }
}

//
// Runs `rounds` rounds of the Miller-Rabin test on the odd `number`, which is
// above 3, with random bases from 2 to number - 2, as OpenSSL's
// ossl_bn_miller_rabin_is_prime does, and returns whether it may be prime.
//
pub fn miller_rabin(
    gpa: Allocator,
    number: *const Managed,
    rounds: u32,
    fill: Fill,
) Allocator.Error!bool {
    assert(number.isOdd());
    assert(number.toConst().orderAgainstScalar(3) == .gt);
    var less_one = try number.clone();
    defer less_one.deinit();
    try less_one.addScalar(&less_one, -1);
    var odd_part = try less_one.clone();
    defer odd_part.deinit();
    var twos: usize = 0;
    while (odd_part.isEven()) {
        try odd_part.shiftRight(&odd_part, 1);
        twos += 1;
    }
    var less_two = try number.clone();
    defer less_two.deinit();
    try less_two.addScalar(&less_two, -2);
    var witness = try Managed.init(gpa);
    defer witness.deinit();
    var value = try Managed.init(gpa);
    defer value.deinit();
    var product = try Managed.init(gpa);
    defer product.deinit();
    var quotient = try Managed.init(gpa);
    defer quotient.deinit();
    var round: u32 = 0;
    outer: while (round < rounds) : (round += 1) {
        // A base from 2 to number - 2: below less_two + 1.
        var bound = try less_two.clone();
        defer bound.deinit();
        try bound.addScalar(&bound, 1);
        try random_range(gpa, &witness, 2, &bound, fill);
        try mod_pow(gpa, &value, &witness, &odd_part, number);
        if (value.toConst().orderAgainstScalar(1) == .eq or value.order(less_one) == .eq) {
            continue;
        }
        var step: usize = 1;
        while (step < twos) : (step += 1) {
            try product.mul(&value, &value);
            try quotient.divFloor(&value, &product, number);
            if (value.order(less_one) == .eq) {
                continue :outer;
            }
            if (value.toConst().orderAgainstScalar(1) == .eq) {
                return false;
            }
        }
        return false;
    }
    return true;
}

//
// Returns whether `number` is prime by trial division with the small primes
// and `checks` Miller-Rabin rounds, bn_is_prime_int in OpenSSL's bn_prime.c
// with its trial division on.
//
pub fn is_prime_with_checks(
    gpa: Allocator,
    number: *const Managed,
    checks: u32,
    fill: Fill,
) Allocator.Error!bool {
    assert(number.isPositive());
    if (number.toConst().orderAgainstScalar(2) == .eq) {
        return true;
    }
    if (number.toConst().orderAgainstScalar(2) == .lt or number.isEven()) {
        return false;
    }
    const divisions = trial_divisions(number.bitCountAbs());
    for (small_primes[1..divisions]) |prime| {
        if (mod_small(number, prime) == 0) {
            return number.toConst().orderAgainstScalar(prime) == .eq;
        }
    }
    if (number.toConst().orderAgainstScalar(3) != .gt) {
        return true;
    }
    return miller_rabin(gpa, number, checks, fill);
}

//
// Returns whether the unsigned big-endian `bytes` are a prime, as node's
// BignumPointer::isPrime does: BN_check_prime, which runs OpenSSL's minimum
// number of rounds for the size, once for each such count `checks` asks for
// beyond it, so a count no higher than the minimum runs it once.
//
pub fn check_prime(gpa: Allocator, bytes: []const u8, checks: u32, fill: Fill) Allocator.Error!bool {
    var number = try from_bytes(gpa, bytes);
    defer number.deinit();
    const minimum = minimum_checks(number.bitCountAbs());
    var repetitions: u32 = 1;
    if (checks > minimum) {
        repetitions = 1 + (checks - 1) / minimum;
    }
    var index: u32 = 0;
    while (index < repetitions) : (index += 1) {
        if (!try is_prime_with_checks(gpa, &number, minimum, fill)) {
            return false;
        }
    }
    return true;
}

//
// Sets `result` to a random number of exactly `bits` bits whose top two bits
// and lowest bit are set, BN_priv_rand_ex with BN_RAND_TOP_TWO and
// BN_RAND_BOTTOM_ODD, or only the top bit with `top_two` false.
//
pub fn random_bits(
    gpa: Allocator,
    result: *Managed,
    bits: usize,
    top_two: bool,
    fill: Fill,
) Allocator.Error!void {
    assert(bits >= 2);
    const length = (bits + 7) / 8;
    const bytes = try gpa.alloc(u8, length);
    defer gpa.free(bytes);
    fill(bytes);
    const top_bit: u3 = @intCast((bits - 1) % 8);
    const mask: u8 = @intCast((@as(u16, 1) << (@as(u4, top_bit) + 1)) - 1);
    bytes[0] &= mask;
    bytes[0] |= @as(u8, 1) << top_bit;
    if (top_two) {
        if (top_bit == 0) {
            bytes[1] |= 0x80;
        } else {
            bytes[0] |= @as(u8, 1) << (top_bit - 1);
        }
    }
    bytes[length - 1] |= 1;
    var made = try from_bytes(gpa, bytes);
    defer made.deinit();
    try result.copy(made.toConst());
    assert(result.bitCountAbs() == bits);
}

//
// Sets `result` to a random candidate of `bits` bits that no small prime
// divides, and that leaves a remainder other than 0 and 1 for each when
// `safe`, so (candidate - 1) / 2 may be prime too: probable_prime in OpenSSL's
// bn_prime.c, which adds 2 (4 when safe) to a random start until the small
// primes pass.
//
pub fn probable_prime(
    gpa: Allocator,
    result: *Managed,
    bits: usize,
    safe: bool,
    fill: Fill,
) Allocator.Error!void {
    const divisions = trial_divisions(bits);
    var mods: [prime_count]u32 = undefined;
    const step: u64 = if (safe) 4 else 2;
    const max_delta: u64 = std.math.maxInt(u64) - @as(u64, small_primes[divisions - 1]);
    again: while (true) {
        try random_bits(gpa, result, bits, true, fill);
        if (safe) {
            // The second-lowest bit too, so the candidate is 3 modulo 4.
            var two = try Managed.initSet(gpa, 2);
            defer two.deinit();
            if (!test_bit(result, 1)) {
                try result.add(result, &two);
            }
        }
        for (small_primes[1..divisions], 1..) |prime, index| {
            mods[index] = mod_small(result, prime);
        }
        var delta: u64 = 0;
        search: while (true) {
            for (small_primes[1..divisions], 1..) |prime, index| {
                if (bits <= 31 and delta <= 0x7fff_ffff) {
                    const word: u64 = result.toInt(u64) catch unreachable;
                    if (@as(u64, prime) * prime > word + delta) {
                        break;
                    }
                }
                const remainder = (mods[index] + delta) % prime;
                const fails = if (safe) remainder <= 1 else remainder == 0;
                if (fails) {
                    delta += step;
                    if (delta > max_delta) {
                        continue :again;
                    }
                    continue :search;
                }
            }
            break;
        }
        try result.addScalar(result, delta);
        if (result.bitCountAbs() != bits) {
            continue;
        }
        return;
    }
}

//
// Sets `result` to a random candidate of `bits` bits that is `rem` modulo
// `add` (1, or 3 when `safe`, with no `rem`) and that no small prime divides,
// probable_prime_dh in OpenSSL's bn_prime.c, which steps by `add` from a
// random start.
//
pub fn probable_prime_dh(
    gpa: Allocator,
    result: *Managed,
    bits: usize,
    safe: bool,
    add: *const Managed,
    rem: ?*const Managed,
    fill: Fill,
) Allocator.Error!void {
    const divisions = trial_divisions(bits);
    var quotient = try Managed.init(gpa);
    defer quotient.deinit();
    var remainder = try Managed.init(gpa);
    defer remainder.deinit();
    try random_bits(gpa, result, bits, false, fill);
    try quotient.divFloor(&remainder, result, add);
    try result.sub(result, &remainder);
    if (rem) |given| {
        try result.add(result, given);
    } else {
        try result.addScalar(result, @as(u32, if (safe) 3 else 1));
    }
    const low: u32 = if (safe) 5 else 3;
    if (result.bitCountAbs() < bits or result.toConst().orderAgainstScalar(low) == .lt) {
        try result.add(result, add);
    }
    search: while (true) {
        for (small_primes[1..divisions]) |prime| {
            if (bits <= 31) {
                const word: u64 = result.toInt(u64) catch std.math.maxInt(u64);
                if (@as(u64, prime) * prime > word) {
                    break;
                }
            }
            const left = mod_small(result, prime);
            const fails = if (safe) left <= 1 else left == 0;
            if (fails) {
                try result.add(result, add);
                continue :search;
            }
        }
        return;
    }
}

//
// Returns a random prime of `bits` bits as unsigned big-endian bytes, as
// node's BignumPointer::generate does with BN_generate_prime_ex: a safe prime
// when `safe`, one that is `rem` modulo `add` when `add` is given (`rem`
// defaulting to 1, or 3 for a safe prime). A size below 2, or a safe prime
// below 6 bits other than 3 with no `add`, fails with BitsTooSmall, as
// OpenSSL's does, and an `add` of zero fails with DivByZero. The caller frees
// the slice.
//
pub fn generate_prime(
    gpa: Allocator,
    bits: usize,
    safe: bool,
    add_bytes: ?[]const u8,
    rem_bytes: ?[]const u8,
    fill: Fill,
) Error![]u8 {
    if (bits < 2) {
        return error.BitsTooSmall;
    }
    if (add_bytes == null and safe and bits < 6 and bits != 3) {
        return error.BitsTooSmall;
    }
    var add: ?Managed = null;
    defer if (add) |*held| held.deinit();
    if (add_bytes) |bytes| {
        add = try from_bytes(gpa, bytes);
        if (add.?.eqlZero()) {
            return error.DivByZero;
        }
    }
    var rem: ?Managed = null;
    defer if (rem) |*held| held.deinit();
    if (rem_bytes) |bytes| {
        rem = try from_bytes(gpa, bytes);
    }
    const checks = minimum_checks(bits);
    var candidate = try Managed.init(gpa);
    defer candidate.deinit();
    var half = try Managed.init(gpa);
    defer half.deinit();
    loop: while (true) {
        if (add) |*given| {
            const rem_pointer: ?*const Managed = if (rem) |*held| held else null;
            try probable_prime_dh(gpa, &candidate, bits, safe, given, rem_pointer, fill);
        } else {
            try probable_prime(gpa, &candidate, bits, safe, fill);
        }
        if (!safe) {
            if (!try is_prime_with_checks(gpa, &candidate, checks, fill)) {
                continue;
            }
            break;
        }
        try half.shiftRight(&candidate, 1);
        var round: u32 = 0;
        while (round < checks) : (round += 1) {
            if (!try is_prime_with_checks(gpa, &candidate, 1, fill)) {
                continue :loop;
            }
            if (!try is_prime_with_checks(gpa, &half, 1, fill)) {
                continue :loop;
            }
        }
        break;
    }
    return to_bytes(gpa, &candidate);
}

test {
    _ = @import("node-crypto-bignum.test.zig");
}
