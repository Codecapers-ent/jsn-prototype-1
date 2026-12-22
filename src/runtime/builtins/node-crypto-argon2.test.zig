//
// Tests node-crypto-argon2.zig through the native module harness: argon2Sync's tags against the
// ones node v26 gives, argon2's callback, and node's validation errors in its order.
//

const std = @import("std");
const crypto_test = @import("node-crypto.test.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const Setup = crypto_test.Setup;
const Runtime = @import("../runtime-state.zig").Runtime;
const Value = value_module.Value;
const expect_error = crypto_test.expect_error;
const number = crypto_test.number;
const outcome_of_method = crypto_test.outcome_of_method;
const property = crypto_test.property;
const text = crypto_test.text;

//
// Returns the parameters node's tests of argon2 start from: the message "password", sixteen bytes
// of 1 as the nonce, 4 lanes, a 32-byte tag, 64 kibibytes and 3 passes, with `extra` fields added.
//
fn parameters(setup: *Setup, extra: []const struct { []const u8, Value }) !Value {
    const rt = setup.rt;
    var nonce = [_]u8{1} ** 16;
    const made = crypto_test.object_of(rt, &.{
        .{ "message", text(rt, "password") },
        .{ "nonce", try crypto_test.buffer_of(setup, &nonce) },
        .{ "parallelism", number(4) },
        .{ "tagLength", number(32) },
        .{ "memory", number(64) },
        .{ "passes", number(3) },
    });
    for (extra) |field| {
        try @import("node-shared.zig").set_property(rt, made, field[0], field[1]);
    }
    return made;
}

test "argon2Sync gives the tags node gives for each variant" {
    var setup: Setup = undefined;
    try setup.init();
    defer setup.deinit();
    const rt = setup.rt;
    const crypto = setup.crypto;
    const id = try crypto_test.method(rt, crypto, "argon2Sync", &.{ text(rt, "argon2id"), try parameters(&setup, &.{}) });
    try crypto_test.expect_hex(&setup, id, "637d3ff247ffc133f8e55ba005c72d489922ee975f199f0907d4264d80fc29e4");
    const i = try crypto_test.method(rt, crypto, "argon2Sync", &.{ text(rt, "argon2i"), try parameters(&setup, &.{}) });
    try crypto_test.expect_hex(&setup, i, "fccd403006ee9a550846d0fb8cf815529b03669e7e474f56d43a1bc174af175c");
    const with_secret = try parameters(&setup, &.{
        .{ "secret", try crypto_test.buffer_of(&setup, "k") },
        .{ "associatedData", text(rt, "ad") },
    });
    const d = try crypto_test.method(rt, crypto, "argon2Sync", &.{ text(rt, "argon2d"), with_secret });
    try crypto_test.expect_hex(&setup, d, "ffb7f1d32901680f2657f74fdb9a1a4744f4b1b8cb6e38702566af16cb6f5158");
    const small = try parameters(&setup, &.{
        .{ "parallelism", number(1) },
        .{ "memory", number(8) },
        .{ "passes", number(1) },
        .{ "tagLength", number(4) },
    });
    const short = try crypto_test.method(rt, crypto, "argon2Sync", &.{ text(rt, "argon2id"), small });
    try crypto_test.expect_hex(&setup, short, "67aa4ecb");
}

test "argon2Sync throws node's validation errors" {
    var setup: Setup = undefined;
    try setup.init();
    defer setup.deinit();
    const rt = setup.rt;
    const crypto = setup.crypto;
    try expect_error(
        rt,
        try outcome_of_method(rt, crypto, "argon2Sync", &.{ text(rt, "argon2x"), try parameters(&setup, &.{}) }),
        "TypeError",
        "ERR_INVALID_ARG_VALUE",
        "The argument 'algorithm' must be one of: 'argon2d', 'argon2i', 'argon2id'. Received 'argon2x'",
    );
    try expect_error(
        rt,
        try outcome_of_method(rt, crypto, "argon2Sync", &.{ text(rt, "argon2id"), try parameters(&setup, &.{.{ "memory", number(8) }}) }),
        "RangeError",
        "ERR_OUT_OF_RANGE",
        "The value of \"parameters.memory\" is out of range. It must be >= 32 && <= 4294967295. Received 8",
    );
    try expect_error(
        rt,
        try outcome_of_method(rt, crypto, "argon2Sync", &.{ text(rt, "argon2id"), try parameters(&setup, &.{.{ "nonce", text(rt, "short") }}) }),
        "RangeError",
        "ERR_OUT_OF_RANGE",
        "The value of \"parameters.nonce.byteLength\" is out of range. It must be >= 8 && <= 4294967295. Received 5",
    );
    try expect_error(
        rt,
        try outcome_of_method(rt, crypto, "argon2Sync", &.{ text(rt, "argon2id"), try parameters(&setup, &.{.{ "message", number(5) }}) }),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        "The \"parameters.message\" property must be of type string or an instance of ArrayBuffer, " ++
            "Buffer, TypedArray, or DataView. Received type number (5)",
    );
    try expect_error(
        rt,
        try outcome_of_method(rt, crypto, "argon2Sync", &.{ text(rt, "argon2id"), try parameters(&setup, &.{.{ "tagLength", number(1.5) }}) }),
        "RangeError",
        "ERR_OUT_OF_RANGE",
        "The value of \"parameters.tagLength\" is out of range. It must be an integer. Received 1.5",
    );
}

test "argon2 calls back after the turn with null and the tag" {
    var setup: Setup = undefined;
    try setup.init();
    defer setup.deinit();
    const rt = setup.rt;
    const recorder = crypto_test.make_recorder(rt);
    _ = try crypto_test.method(rt, setup.crypto, "argon2", &.{ text(rt, "argon2id"), try parameters(&setup, &.{}), recorder.callback });
    try crypto_test.expect_number(try property(rt, recorder.state, "count"), 0);
    const result = try crypto_test.recorded_result(rt, &recorder);
    try crypto_test.expect_hex(&setup, result, "637d3ff247ffc133f8e55ba005c72d489922ee975f199f0907d4264d80fc29e4");
}
