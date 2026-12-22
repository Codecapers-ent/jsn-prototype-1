//
// Tests node-crypto-bignum.zig: the byte conversions, modular power, the
// probable-prime test and the random prime generator, with a seeded random
// source so each run draws the same numbers.
//

const std = @import("std");
const bignum = @import("node-crypto-bignum.zig");

const expect = std.testing.expect;
const expectEqual = std.testing.expectEqual;
const expectEqualSlices = std.testing.expectEqualSlices;
const expectError = std.testing.expectError;
const Managed = std.math.big.int.Managed;

//
// The seeded generator the tests draw random bytes from.
//
var test_random = std.Random.DefaultPrng.init(0x6a736e);

//
// Fills `buffer` from test_random, the Fill the tests pass.
//
fn test_fill(buffer: []u8) void {
    test_random.random().bytes(buffer);
}

test "small_primes starts with 2, 3, 5 and holds prime_count primes" {
    try expectEqual(2, bignum.small_primes[0]);
    try expectEqual(3, bignum.small_primes[1]);
    try expectEqual(5, bignum.small_primes[2]);
    try expectEqual(17863, bignum.small_primes[bignum.prime_count - 1]);
}

test "from_bytes and to_bytes round-trip, dropping leading zero bytes" {
    const gpa = std.testing.allocator;
    var number = try bignum.from_bytes(gpa, &.{ 0, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08, 0x09 });
    defer number.deinit();
    const bytes = try bignum.to_bytes(gpa, &number);
    defer gpa.free(bytes);
    try expectEqualSlices(u8, &.{ 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08, 0x09 }, bytes);
    var zero = try bignum.from_bytes(gpa, &.{});
    defer zero.deinit();
    const none = try bignum.to_bytes(gpa, &zero);
    defer gpa.free(none);
    try expectEqual(0, none.len);
}

test "mod_small and mod_pow agree with integer arithmetic" {
    const gpa = std.testing.allocator;
    var number = try Managed.initSet(gpa, 0x1234_5678_9abc_def0_1122_3344);
    defer number.deinit();
    try expectEqual(@as(u32, @intCast(0x1234_5678_9abc_def0_1122_3344 % 17863)), bignum.mod_small(&number, 17863));
    var base = try Managed.initSet(gpa, 4);
    defer base.deinit();
    var exponent = try Managed.initSet(gpa, 13);
    defer exponent.deinit();
    var modulus = try Managed.initSet(gpa, 497);
    defer modulus.deinit();
    var result = try Managed.init(gpa);
    defer result.deinit();
    try bignum.mod_pow(gpa, &result, &base, &exponent, &modulus);
    try expectEqual(445, try result.toInt(u32));
}

test "check_prime tells primes from composites as OpenSSL does" {
    const gpa = std.testing.allocator;
    try expect(!try bignum.check_prime(gpa, &.{}, 0, test_fill));
    try expect(!try bignum.check_prime(gpa, &.{1}, 0, test_fill));
    try expect(try bignum.check_prime(gpa, &.{2}, 0, test_fill));
    try expect(try bignum.check_prime(gpa, &.{3}, 0, test_fill));
    try expect(try bignum.check_prime(gpa, &.{ 0, 7 }, 0, test_fill));
    try expect(!try bignum.check_prime(gpa, &.{9}, 0, test_fill));
    // 2^61 - 1, a Mersenne prime past the small primes.
    try expect(try bignum.check_prime(gpa, &.{ 0x1f, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff }, 200, test_fill));
    // 561 = 3 * 11 * 17, a Carmichael number, and 2^61 + 1.
    try expect(!try bignum.check_prime(gpa, &.{ 0x02, 0x31 }, 0, test_fill));
    try expect(!try bignum.check_prime(gpa, &.{ 0x20, 0, 0, 0, 0, 0, 0, 0x01 }, 0, test_fill));
    // 18446744073709551557, the largest prime below 2^64, and
    // (2^61 - 1) * (2^31 - 1), a product of two primes no small prime divides.
    try expect(try bignum.check_prime(gpa, &.{ 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xc5 }, 0, test_fill));
    try expect(!try bignum.check_prime(gpa, &.{ 0x0f, 0xff, 0xff, 0xff, 0xdf, 0xff, 0xff, 0xff, 0x80, 0x00, 0x00, 0x01 }, 0, test_fill));
}

test "generate_prime gives primes of the size asked for, and refuses sizes OpenSSL refuses" {
    const gpa = std.testing.allocator;
    try expectError(error.BitsTooSmall, bignum.generate_prime(gpa, 1, false, null, null, test_fill));
    try expectError(error.BitsTooSmall, bignum.generate_prime(gpa, 2, true, null, null, test_fill));
    try expectError(error.BitsTooSmall, bignum.generate_prime(gpa, 5, true, null, null, test_fill));
    try expectError(error.DivByZero, bignum.generate_prime(gpa, 8, false, &.{}, null, test_fill));
    const two = try bignum.generate_prime(gpa, 2, false, null, null, test_fill);
    defer gpa.free(two);
    try expectEqualSlices(u8, &.{3}, two);
    const three = try bignum.generate_prime(gpa, 3, true, null, null, test_fill);
    defer gpa.free(three);
    try expectEqualSlices(u8, &.{7}, three);
    for ([_]usize{ 8, 16, 33, 64, 128, 256 }) |bits| {
        const made = try bignum.generate_prime(gpa, bits, false, null, null, test_fill);
        defer gpa.free(made);
        var number = try bignum.from_bytes(gpa, made);
        defer number.deinit();
        try expectEqual(bits, number.bitCountAbs());
        try expect(try bignum.check_prime(gpa, made, 0, test_fill));
    }
}

test "generate_prime keeps add and rem, and makes safe primes" {
    const gpa = std.testing.allocator;
    const made = try bignum.generate_prime(gpa, 8, false, &.{12}, &.{11}, test_fill);
    defer gpa.free(made);
    try expectEqual(1, made.len);
    try expectEqual(11, made[0] % 12);
    try expect(made[0] >= 128);
    const fives = try bignum.generate_prime(gpa, 16, false, &.{5}, null, test_fill);
    defer gpa.free(fives);
    var five_number = try bignum.from_bytes(gpa, fives);
    defer five_number.deinit();
    try expectEqual(1, bignum.mod_small(&five_number, 5));
    const safe = try bignum.generate_prime(gpa, 32, true, null, null, test_fill);
    defer gpa.free(safe);
    var number = try bignum.from_bytes(gpa, safe);
    defer number.deinit();
    try expectEqual(32, number.bitCountAbs());
    var half = try Managed.init(gpa);
    defer half.deinit();
    try half.shiftRight(&number, 1);
    const half_bytes = try bignum.to_bytes(gpa, &half);
    defer gpa.free(half_bytes);
    try expect(try bignum.check_prime(gpa, half_bytes, 0, test_fill));
}
