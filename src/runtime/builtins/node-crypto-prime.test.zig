//
// Tests node-crypto-prime.zig through the native module harness: the four
// prime functions node:crypto gives, their results, their callbacks and the
// validation errors node gives, in node's order.
//

const std = @import("std");
const bigint = @import("../bigint.zig");
const crypto_test = @import("node-crypto.test.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const Setup = crypto_test.Setup;
const expect_error = crypto_test.expect_error;
const outcome_of_method = crypto_test.outcome_of_method;
const property = crypto_test.property;
const text = crypto_test.text;
const number = crypto_test.number;
const undefined_value = value_module.undefined_value;

test "checkPrimeSync tells primes from composites, from a BigInt or bytes" {
    var setup: Setup = undefined;
    try setup.init();
    defer setup.deinit();
    const rt = setup.rt;
    const crypto = setup.crypto;
    const cases = [_]struct { i64, bool }{
        .{ 0, false }, .{ 1, false }, .{ 2, true },   .{ 3, true },
        .{ 9, false }, .{ 561, false }, .{ 7919, true }, .{ 2147483647, true },
    };
    for (cases) |case| {
        const candidate = bigint.from_integer(rt, case[0]);
        const result = try crypto_test.method(rt, crypto, "checkPrimeSync", &.{candidate});
        try crypto_test.expect_bool(result, case[1]);
    }
    const bytes = try crypto_test.buffer_of(&setup, &.{ 0, 7 });
    try crypto_test.expect_bool(try crypto_test.method(rt, crypto, "checkPrimeSync", &.{bytes}), true);
    const empty = try crypto_test.buffer_of(&setup, &.{});
    try crypto_test.expect_bool(try crypto_test.method(rt, crypto, "checkPrimeSync", &.{empty}), false);
}

test "checkPrimeSync and checkPrime throw node's validation errors" {
    var setup: Setup = undefined;
    try setup.init();
    defer setup.deinit();
    const rt = setup.rt;
    const crypto = setup.crypto;
    try expect_error(
        rt,
        try outcome_of_method(rt, crypto, "checkPrimeSync", &.{text(rt, "x")}),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        "The \"candidate\" argument must be of type bigint or an instance of ArrayBuffer, " ++
            "TypedArray, Buffer, or DataView. Received type string ('x')",
    );
    try expect_error(
        rt,
        try outcome_of_method(rt, crypto, "checkPrimeSync", &.{bigint.from_integer(rt, -1)}),
        "RangeError",
        "ERR_OUT_OF_RANGE",
        "The value of \"candidate\" is out of range. It must be >= 0. Received -1n",
    );
    const options = crypto_test.object_of(rt, &.{.{ "checks", number(-1) }});
    try expect_error(
        rt,
        try outcome_of_method(rt, crypto, "checkPrimeSync", &.{ bigint.from_integer(rt, 5), options }),
        "RangeError",
        "ERR_OUT_OF_RANGE",
        "The value of \"options.checks\" is out of range. It must be >= 0 && <= 2147483647. Received -1",
    );
    const empty = crypto_test.object_of(rt, &.{});
    try expect_error(
        rt,
        try outcome_of_method(rt, crypto, "checkPrime", &.{ bigint.from_integer(rt, 5), empty }),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        "The \"callback\" argument must be of type function. Received undefined",
    );
}

test "checkPrime calls back after the turn with undefined and the answer" {
    var setup: Setup = undefined;
    try setup.init();
    defer setup.deinit();
    const rt = setup.rt;
    const recorder = crypto_test.make_recorder(rt);
    _ = try crypto_test.method(rt, setup.crypto, "checkPrime", &.{ bigint.from_integer(rt, 13), recorder.callback });
    try crypto_test.expect_number(try property(rt, recorder.state, "count"), 0);
    try crypto_test.drain(rt);
    try crypto_test.expect_number(try property(rt, recorder.state, "count"), 1);
    try testing.expectEqual(undefined_value, try property(rt, recorder.state, "error"));
    try crypto_test.expect_bool(try property(rt, recorder.state, "result"), true);
}

test "generatePrimeSync gives an ArrayBuffer or a BigInt of the size asked for" {
    var setup: Setup = undefined;
    try setup.init();
    defer setup.deinit();
    const rt = setup.rt;
    const crypto = setup.crypto;
    const buffer = try crypto_test.method(rt, crypto, "generatePrimeSync", &.{number(2)});
    try crypto_test.expect_number(try property(rt, buffer, "byteLength"), 1);
    const options = crypto_test.object_of(rt, &.{.{ "bigint", value_module.true_value }});
    const made = try crypto_test.method(rt, crypto, "generatePrimeSync", &.{ number(64), options });
    try testing.expect(value_module.is_bigint(made));
    try testing.expectEqual(64, bigint.const_of(made).bitCountAbs());
    try crypto_test.expect_bool(try crypto_test.method(rt, crypto, "checkPrimeSync", &.{made}), true);
}

test "generatePrimeSync throws OpenSSL's and node's errors" {
    var setup: Setup = undefined;
    try setup.init();
    defer setup.deinit();
    const rt = setup.rt;
    const crypto = setup.crypto;
    const outcome = try outcome_of_method(rt, crypto, "generatePrimeSync", &.{number(1)});
    try expect_error(
        rt,
        outcome,
        "Error",
        "ERR_OSSL_BN_BITS_TOO_SMALL",
        "error:01800076:bignum routines::bits too small",
    );
    try crypto_test.expect_text(rt, try property(rt, outcome.thrown, "library"), "bignum routines");
    try crypto_test.expect_text(rt, try property(rt, outcome.thrown, "reason"), "bits too small");
    try expect_error(
        rt,
        try outcome_of_method(rt, crypto, "generatePrimeSync", &.{number(0)}),
        "RangeError",
        "ERR_OUT_OF_RANGE",
        "The value of \"size\" is out of range. It must be >= 1 && <= 2147483647. Received 0",
    );
    const big_add = crypto_test.object_of(rt, &.{.{ "add", bigint.from_integer(rt, 300) }});
    try expect_error(
        rt,
        try outcome_of_method(rt, crypto, "generatePrimeSync", &.{ number(8), big_add }),
        "RangeError",
        "ERR_OUT_OF_RANGE",
        "invalid options.add",
    );
    const bad_rem = crypto_test.object_of(rt, &.{
        .{ "add", bigint.from_integer(rt, 12) },
        .{ "rem", bigint.from_integer(rt, 13) },
    });
    try expect_error(
        rt,
        try outcome_of_method(rt, crypto, "generatePrimeSync", &.{ number(8), bad_rem }),
        "RangeError",
        "ERR_OUT_OF_RANGE",
        "invalid options.rem",
    );
    const zero_add = crypto_test.object_of(rt, &.{.{ "add", bigint.from_integer(rt, 0) }});
    try expect_error(
        rt,
        try outcome_of_method(rt, crypto, "generatePrimeSync", &.{ number(8), zero_add }),
        "Error",
        "ERR_OSSL_BN_DIV_BY_ZERO",
        "error:01800067:bignum routines::div by zero",
    );
    const bad_safe = crypto_test.object_of(rt, &.{.{ "safe", number(1) }});
    try expect_error(
        rt,
        try outcome_of_method(rt, crypto, "generatePrimeSync", &.{ number(8), bad_safe }),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        "The \"options.safe\" property must be of type boolean. Received type number (1)",
    );
    try expect_error(
        rt,
        try outcome_of_method(rt, crypto, "generatePrimeSync", &.{ number(8), value_module.null_value }),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        "The \"options\" argument must be of type object. Received null",
    );
}

test "generatePrime calls back with undefined and the prime, or the error alone" {
    var setup: Setup = undefined;
    try setup.init();
    defer setup.deinit();
    const rt = setup.rt;
    const crypto = setup.crypto;
    const good = crypto_test.make_recorder(rt);
    _ = try crypto_test.method(rt, crypto, "generatePrime", &.{ number(16), good.callback });
    const bad = crypto_test.make_recorder(rt);
    _ = try crypto_test.method(rt, crypto, "generatePrime", &.{ number(1), bad.callback });
    try crypto_test.drain(rt);
    try testing.expectEqual(undefined_value, try property(rt, good.state, "error"));
    try crypto_test.expect_number(try property(rt, try property(rt, good.state, "result"), "byteLength"), 2);
    const thrown = try property(rt, bad.state, "error");
    try crypto_test.expect_text(rt, try property(rt, thrown, "code"), "ERR_OSSL_BN_BITS_TOO_SMALL");
    try testing.expectEqual(undefined_value, try property(rt, bad.state, "result"));
}
