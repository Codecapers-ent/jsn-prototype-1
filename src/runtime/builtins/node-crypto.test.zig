//
// Tests node-crypto.zig: the cipher table and its lookup, the name lists
// node gives, the export order, the constants table, the Web Crypto
// algorithm names and the JWK algorithm names, and the module surface
// driven through the native module harness: hashes, HMACs, ciphers,
// random values, key derivation, secret keys, the operations that throw
// ERR_NOT_IMPLEMENTED and the Web Crypto operations, with known-answer
// values and the validation errors node gives. The algorithms themselves
// are tested in node-crypto-core.test.zig.
//

const std = @import("std");
const array_module = @import("../array.zig");
const core = @import("node-crypto-core.zig");
const define = @import("define.zig");
const event_loop = @import("../event-loop.zig");
const function = @import("../function.zig");
const node_crypto = @import("node-crypto.zig");
const node_modules_test = @import("node-modules.test.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const Runtime = runtime_state.Runtime;
const Value = value_module.Value;
const null_value = value_module.null_value;
const undefined_value = value_module.undefined_value;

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

//
// A full runtime with every native module evaluated, holding the
// node:crypto default export and the Buffer constructor the tests make
// byte values with. The struct must not move between init and deinit,
// because the runtime and the module records hold addresses into it.
//
const Setup = struct {
    //
    // The test runtime on the host.
    //
    host: test_runtime.TestRuntime,

    //
    // The native module records and export cells.
    //
    modules: node_modules_test.NativeModules,

    //
    // The runtime the host made.
    //
    rt: *Runtime,

    //
    // The node:crypto default export object.
    //
    crypto: Value,

    //
    // The Buffer constructor from node:buffer.
    //
    buffer: Value,

    //
    // Makes the runtime, evaluates every native module and reads the
    // crypto and Buffer values. Inline, so the collector's stack scan
    // covers the calling test's locals.
    //
    pub inline fn init(self: *Setup) !void {
        self.host.init();
        self.rt = self.host.rt;
        try self.modules.init(self.rt);
        self.crypto = self.modules.export_of("node:crypto", "default");
        self.buffer = self.modules.export_of("node:buffer", "Buffer");
    }

    //
    // Frees the module records and then the runtime.
    //
    pub fn deinit(self: *Setup) void {
        self.modules.deinit(self.rt);
        self.host.deinit();
    }
};

//
// Returns property `name` of `target`, failing the test when reading it
// throws.
//
fn property(rt: *Runtime, target: Value, name: []const u8) !Value {
    return node_shared.property(rt, target, name);
}

//
// Returns a string value for Latin-1 text.
//
fn text(rt: *Runtime, bytes: []const u8) Value {
    return test_runtime.text(rt, bytes);
}

//
// Returns a number value.
//
fn number(value: f64) Value {
    return test_runtime.number(value);
}

//
// Calls method `name` of `target` with `arguments`, failing the test when
// the call throws.
//
fn method(rt: *Runtime, target: Value, name: []const u8, arguments: []const Value) !Value {
    return node_shared.call_method(rt, target, name, arguments);
}

//
// Calls `callee` with `this` and `arguments`, returning the value or the
// thrown value as an outcome for the error checks.
//
fn outcome_of_call(
    rt: *Runtime,
    callee: Value,
    this: Value,
    arguments: []const Value,
) test_runtime.Outcome {
    return test_runtime.outcome_of(rt, function.call(rt, callee, this, arguments));
}

//
// Calls method `name` of `target` and returns the outcome, for calls the
// test expects to throw.
//
fn outcome_of_method(
    rt: *Runtime,
    target: Value,
    name: []const u8,
    arguments: []const Value,
) !test_runtime.Outcome {
    const callee = try property(rt, target, name);
    return outcome_of_call(rt, callee, target, arguments);
}

//
// Constructs `constructor` with `arguments` and returns the outcome, as
// `new` does.
//
fn outcome_of_construct(
    rt: *Runtime,
    constructor: Value,
    arguments: []const Value,
) test_runtime.Outcome {
    return test_runtime.outcome_of(
        rt,
        function.construct(rt, constructor, arguments, constructor),
    );
}

//
// Checks that `value` is a string with the Latin-1 text `expected`.
//
fn expect_text(rt: *Runtime, value: Value, expected: []const u8) !void {
    try testing.expect(value_module.is_string(value));
    if (!string.equals_latin1(rt, value, expected)) {
        const units = string.units_of(rt, value);
        if (units.latin1) |held| {
            std.debug.print("expected text \"{s}\", found \"{s}\"\n", .{ expected, held });
        } else {
            std.debug.print("expected text \"{s}\", found a UTF-16 string\n", .{expected});
        }
        return error.TestUnexpectedResult;
    }
}

//
// Checks that `value` is the number `expected`.
//
fn expect_number(value: Value, expected: f64) !void {
    try testing.expect(value_module.is_number(value));
    try testing.expectEqual(expected, value_module.to_number_unchecked(value));
}

//
// Checks that `value` is the boolean `expected`.
//
fn expect_bool(value: Value, expected: bool) !void {
    if (expected) {
        try testing.expectEqual(value_module.true_value, value);
    } else {
        try testing.expectEqual(value_module.false_value, value);
    }
}

//
// Returns a Buffer holding `bytes`, through Buffer.from of their Latin-1
// text.
//
fn buffer_of(setup: *Setup, bytes: []const u8) !Value {
    const words = string.string_from_latin1(setup.rt, bytes);
    return method(setup.rt, setup.buffer, "from", &.{ words, text(setup.rt, "latin1") });
}

//
// Returns a Buffer of `size` bytes each holding `fill`, through
// Buffer.alloc.
//
fn buffer_alloc(setup: *Setup, size: f64, fill: f64) !Value {
    return method(setup.rt, setup.buffer, "alloc", &.{ number(size), number(fill) });
}

//
// Returns a Buffer holding the text `words` in UTF-8, through Buffer.from.
//
fn buffer_text(setup: *Setup, words: []const u8) !Value {
    return method(setup.rt, setup.buffer, "from", &.{text(setup.rt, words)});
}

//
// Checks that the bytes `value` holds, as a Buffer, TypedArray or
// ArrayBuffer, are the bytes `expected_hex` names in hexadecimal.
//
fn expect_hex(setup: *Setup, value: Value, expected_hex: []const u8) !void {
    const made = try method(setup.rt, setup.buffer, "from", &.{value});
    const words = try method(setup.rt, made, "toString", &.{text(setup.rt, "hex")});
    try expect_text(setup.rt, words, expected_hex);
}

//
// Checks that the Buffer `value` holds the text `expected` in UTF-8.
//
fn expect_buffer_text(setup: *Setup, value: Value, expected: []const u8) !void {
    const words = try method(setup.rt, value, "toString", &.{});
    try expect_text(setup.rt, words, expected);
}

//
// Checks that `value` is a Buffer of `length` bytes.
//
fn expect_buffer_length(setup: *Setup, value: Value, length: f64) !void {
    const is_buffer = try method(setup.rt, setup.buffer, "isBuffer", &.{value});
    try expect_bool(is_buffer, true);
    try expect_number(try property(setup.rt, value, "length"), length);
}

//
// Returns a plain object holding the fields given, in order, as an options
// or algorithm object a test passes in.
//
fn object_of(rt: *Runtime, fields: []const struct { []const u8, Value }) Value {
    const made = object.create_plain_object(rt);
    for (fields) |field| {
        node_shared.define_data(
            rt,
            made,
            field[0],
            field[1],
            property_table.attribute.default_data,
        );
    }
    return made;
}

//
// Returns an array holding the values given, in order.
//
fn array_of(rt: *Runtime, values: []const Value) Value {
    const made = node_shared.make_array(rt);
    for (values) |value| {
        array_module.append(rt, made, value);
    }
    return made;
}

//
// Returns an array of the strings given, in order, as a usages list.
//
fn text_array_of(rt: *Runtime, words: []const []const u8) Value {
    const made = node_shared.make_array(rt);
    for (words) |word| {
        array_module.append(rt, made, text(rt, word));
    }
    return made;
}

//
// Checks that the array `value` holds the strings `expected` in order.
//
fn expect_text_array(rt: *Runtime, value: Value, expected: []const []const u8) !void {
    try testing.expectEqual(@as(u64, expected.len), array_module.length_of(value));
    for (expected, 0..) |word, index| {
        const held = try object.get_property(rt, value, object.index_key(@intCast(index)));
        try expect_text(rt, held, word);
    }
}

//
// Returns the own enumerable string keys of `target` in Object.keys order.
//
fn keys_of(rt: *Runtime, target: Value) !Value {
    const object_global = try node_shared.read_global(rt, "Object");
    return method(rt, object_global, "keys", &.{target});
}

//
// Checks whether `value` is an instance of `constructor`, by walking its
// prototype chain to the constructor's prototype.
//
fn is_instance(rt: *Runtime, value: Value, constructor: Value) !bool {
    const wanted = try property(rt, constructor, "prototype");
    var current = try object.get_prototype_of(rt, value);
    while (value_module.is_object(current)) {
        if (current == wanted) {
            return true;
        }
        current = try object.get_prototype_of(rt, current);
    }
    return false;
}

//
// Checks that `outcome` threw an error whose name is `name`, whose code
// is `code` when one is given (an empty code means the error holds no
// code property, and no code skips the check for a DOMException, whose
// code is a number) and whose message is `message` when one is given.
//
fn expect_error(
    rt: *Runtime,
    outcome: test_runtime.Outcome,
    name: []const u8,
    code: ?[]const u8,
    message: ?[]const u8,
) !void {
    switch (outcome) {
        .value => return error.TestExpectedThrow,
        .thrown => |thrown| {
            try testing.expect(value_module.is_object(thrown));
            try expect_text(rt, try property(rt, thrown, "name"), name);
            if (code) |expected_code| {
                if (expected_code.len > 0) {
                    try expect_text(rt, try property(rt, thrown, "code"), expected_code);
                } else {
                    try testing.expectEqual(
                        undefined_value,
                        try property(rt, thrown, "code"),
                    );
                }
            }
            if (message) |words| {
                try expect_text(rt, try property(rt, thrown, "message"), words);
            }
        },
    }
}

//
// Runs the immediates and microtasks queued on `rt` until none are left,
// failing the test when a callback or job throws or a rejection is left
// unhandled.
//
fn drain(rt: *Runtime) !void {
    var rounds: u32 = 0;
    while (rounds < 100) : (rounds += 1) {
        try testing.expectEqual(event_loop.Outcome.completed, event_loop.drain_microtasks(rt));
        if (!event_loop.has_pending_immediates(rt)) {
            return;
        }
        try testing.expectEqual(event_loop.Outcome.completed, event_loop.run_immediates(rt));
    }
    return error.TestUnexpectedResult;
}

//
// A callback the tests hand to the callback forms, with the state its
// calls are recorded in: how many calls, and the error and result of the
// last one.
//
const Recorder = struct {
    //
    // The state record the callback writes.
    //
    state: Value,

    //
    // The callback function itself.
    //
    callback: Value,
};

//
// Records a callback call in the held state: the count, the error and
// the result.
//
fn record_call(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const held = node_shared.state_of(call);
    const count = try node_shared.state_get(rt, held, "count");
    var calls: f64 = 0;
    if (value_module.is_number(count)) {
        calls = value_module.to_number_unchecked(count);
    }
    node_shared.state_set(rt, held, "count", number(calls + 1));
    node_shared.state_set(rt, held, "error", define.argument(call, 0));
    node_shared.state_set(rt, held, "result", define.argument(call, 1));
    return undefined_value;
}

//
// Makes a Recorder whose callback has not been called.
//
fn make_recorder(rt: *Runtime) Recorder {
    const state = node_shared.make_state(rt);
    node_shared.state_set(rt, state, "count", number(0));
    const callback = node_shared.make_plain_function(rt, record_call, "", 2, state);
    return .{ .state = state, .callback = callback };
}

//
// Checks that `recorder` was called once, after draining, with a null
// error, and returns the result it was called with.
//
fn recorded_result(rt: *Runtime, recorder: *const Recorder) !Value {
    try drain(rt);
    try expect_number(try property(rt, recorder.state, "count"), 1);
    try testing.expectEqual(null_value, try property(rt, recorder.state, "error"));
    return property(rt, recorder.state, "result");
}

//
// Records a promise fulfilment in the held state, for await_outcome.
//
fn record_fulfilled(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const held = node_shared.state_of(call);
    node_shared.state_set(rt, held, "settled", text(rt, "fulfilled"));
    node_shared.state_set(rt, held, "value", define.argument(call, 0));
    return undefined_value;
}

//
// Records a promise rejection in the held state, for await_outcome.
//
fn record_rejected(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const held = node_shared.state_of(call);
    node_shared.state_set(rt, held, "settled", text(rt, "rejected"));
    node_shared.state_set(rt, held, "value", define.argument(call, 0));
    return undefined_value;
}

//
// Waits for `promise_value` by attaching reactions and draining until it
// settles, and returns its outcome. The promise must be thenable, as
// every Web Crypto operation gives.
//
fn await_outcome(rt: *Runtime, promise_value: Value) !test_runtime.Outcome {
    try testing.expect(value_module.is_object(promise_value));
    const then = try property(rt, promise_value, "then");
    try testing.expect(object.is_callable(then));
    const held = node_shared.make_state(rt);
    node_shared.state_set(rt, held, "settled", text(rt, "pending"));
    const on_fulfilled = node_shared.make_plain_function(rt, record_fulfilled, "", 1, held);
    const on_rejected = node_shared.make_plain_function(rt, record_rejected, "", 1, held);
    _ = try method(rt, promise_value, "then", &.{ on_fulfilled, on_rejected });
    var rounds: u32 = 0;
    while (rounds < 100) : (rounds += 1) {
        const settled = try property(rt, held, "settled");
        if (!string.equals_latin1(rt, settled, "pending")) {
            const value = try property(rt, held, "value");
            if (string.equals_latin1(rt, settled, "fulfilled")) {
                return .{ .value = value };
            }
            return .{ .thrown = value };
        }
        try drain(rt);
    }
    return error.TestUnexpectedResult;
}

//
// Waits for `promise_value` and returns its fulfilled value, failing the
// test when it rejects.
//
fn await_value(rt: *Runtime, promise_value: Value) !Value {
    switch (try await_outcome(rt, promise_value)) {
        .value => |value| return value,
        .thrown => return error.TestUnexpectedThrow,
    }
}

//
// Checks that `promise_value` rejects with an error whose name is
// `name` and whose message is `message` when one is given.
//
fn expect_rejected(
    rt: *Runtime,
    promise_value: Value,
    name: []const u8,
    message: ?[]const u8,
) !void {
    const outcome = try await_outcome(rt, promise_value);
    switch (outcome) {
        .value => return error.TestExpectedThrow,
        .thrown => |thrown| {
            try expect_text(rt, try property(rt, thrown, "name"), name);
            if (message) |words| {
                try expect_text(rt, try property(rt, thrown, "message"), words);
            }
        },
    }
}

//
// Returns a Uint8Array holding `bytes`.
//
fn uint8_of(rt: *Runtime, bytes: []const u8) !Value {
    const constructor = try node_shared.read_global(rt, "Uint8Array");
    const made = try function.construct(
        rt,
        constructor,
        &.{number(@floatFromInt(bytes.len))},
        constructor,
    );
    for (bytes, 0..) |byte, index| {
        try object.set_property(
            rt,
            made,
            object.index_key(@intCast(index)),
            number(@floatFromInt(byte)),
        );
    }
    return made;
}

//
// Returns a Uint8Array of `size` bytes each holding `fill`.
//
fn uint8_alloc(rt: *Runtime, size: f64, fill: f64) !Value {
    const constructor = try node_shared.read_global(rt, "Uint8Array");
    const made = try function.construct(rt, constructor, &.{number(size)}, constructor);
    _ = try method(rt, made, "fill", &.{number(fill)});
    return made;
}

//
// Returns an ArrayBuffer holding `bytes`.
//
fn array_buffer_of(rt: *Runtime, bytes: []const u8) !Value {
    const view = try uint8_of(rt, bytes);
    return property(rt, view, "buffer");
}

//
// Checks that `value` is a UUID string of the version given: 36
// characters, dashes in place, the version digit and a variant digit of
// 8, 9, a or b, and hexadecimal digits elsewhere.
//
fn expect_uuid(rt: *Runtime, value: Value, version: u8) !void {
    try testing.expect(value_module.is_string(value));
    const units = string.units_of(rt, value);
    try testing.expect(units.latin1 != null);
    const words = units.latin1.?;
    try testing.expectEqual(@as(usize, 36), words.len);
    for (words, 0..) |character, index| {
        if (index == 8 or index == 13 or index == 18 or index == 23) {
            try testing.expectEqual(@as(u8, '-'), character);
        } else {
            try testing.expect(std.ascii.isHex(character));
            try testing.expect(!std.ascii.isUpper(character));
        }
    }
    try testing.expectEqual(version, words[14]);
    try testing.expect(std.mem.indexOfScalar(u8, "89ab", words[19]) != null);
}

//
// Checks the module object: its keys in node's order, each function's
// name and length, the named exports holding the same values, the
// webcrypto, subtle and getRandomValues getters, the class prototypes
// and their methods, and getFips, setFips, setEngine and secureHeapUsed.
//
test "the module object holds node's exports in node's order" {
    var setup: Setup = undefined;
    try setup.init();
    defer setup.deinit();
    const rt = setup.rt;
    const crypto = setup.crypto;
    try expect_text_array(rt, try keys_of(rt, crypto), &node_crypto.export_names);
    // Each case is the export name, the function name and the length node
    // gives, for every function and class the module exports.
    const cases = [_]struct { []const u8, []const u8, f64 }{
        .{ "argon2", "argon2", 3 },
        .{ "argon2Sync", "argon2Sync", 2 },
        .{ "checkPrime", "checkPrime", 1 },
        .{ "checkPrimeSync", "checkPrimeSync", 1 },
        .{ "createCipheriv", "createCipheriv", 4 },
        .{ "createDecipheriv", "createDecipheriv", 4 },
        .{ "createDiffieHellman", "createDiffieHellman", 4 },
        .{ "createDiffieHellmanGroup", "createDiffieHellmanGroup", 1 },
        .{ "createECDH", "createECDH", 1 },
        .{ "createHash", "createHash", 2 },
        .{ "createHmac", "createHmac", 3 },
        .{ "createMac", "createMac", 3 },
        .{ "createPrivateKey", "createPrivateKey", 1 },
        .{ "createPublicKey", "createPublicKey", 1 },
        .{ "createSecretKey", "createSecretKey", 2 },
        .{ "createSign", "createSign", 2 },
        .{ "createVerify", "createVerify", 2 },
        .{ "diffieHellman", "diffieHellman", 2 },
        .{ "generatePrime", "generatePrime", 3 },
        .{ "generatePrimeSync", "generatePrimeSync", 1 },
        .{ "getCiphers", "", 0 },
        .{ "getCipherInfo", "getCipherInfo", 1 },
        .{ "getCurves", "", 0 },
        .{ "getDiffieHellman", "createDiffieHellmanGroup", 1 },
        .{ "getHashes", "", 0 },
        .{ "getMacs", "", 0 },
        .{ "hkdf", "hkdf", 6 },
        .{ "hkdfSync", "hkdfSync", 5 },
        .{ "parsePKCS12", "parsePKCS12", 1 },
        .{ "pbkdf2", "pbkdf2", 6 },
        .{ "pbkdf2Sync", "pbkdf2Sync", 5 },
        .{ "generateKeyPair", "generateKeyPair", 3 },
        .{ "generateKeyPairSync", "generateKeyPairSync", 2 },
        .{ "generateKey", "generateKey", 3 },
        .{ "generateKeySync", "generateKeySync", 2 },
        .{ "privateDecrypt", "", 2 },
        .{ "privateEncrypt", "", 2 },
        .{ "publicDecrypt", "", 2 },
        .{ "publicEncrypt", "", 2 },
        .{ "randomBytes", "randomBytes", 2 },
        .{ "randomFill", "randomFill", 4 },
        .{ "randomFillSync", "randomFillSync", 1 },
        .{ "randomInt", "randomInt", 3 },
        .{ "randomUUID", "randomUUID", 1 },
        .{ "randomUUIDv7", "randomUUIDv7", 1 },
        .{ "scrypt", "scrypt", 4 },
        .{ "scryptSync", "scryptSync", 3 },
        .{ "sign", "signOneShot", 4 },
        .{ "setEngine", "setEngine", 2 },
        .{ "timingSafeEqual", "", 0 },
        .{ "getFips", "getFips", 0 },
        .{ "setFips", "setFips", 1 },
        .{ "verify", "verifyOneShot", 5 },
        .{ "hash", "hash", 3 },
        .{ "encapsulate", "encapsulate", 2 },
        .{ "decapsulate", "decapsulate", 3 },
        .{ "Certificate", "Certificate", 0 },
        .{ "Cipheriv", "Cipheriv", 4 },
        .{ "Decipheriv", "Decipheriv", 4 },
        .{ "DiffieHellman", "DiffieHellman", 4 },
        .{ "DiffieHellmanGroup", "DiffieHellmanGroup", 1 },
        .{ "ECDH", "ECDH", 1 },
        .{ "Hash", "deprecated", 2 },
        .{ "Hmac", "deprecated", 3 },
        .{ "KeyObject", "KeyObject", 2 },
        .{ "Sign", "Sign", 2 },
        .{ "Verify", "Verify", 2 },
        .{ "X509Certificate", "X509Certificate", 1 },
        .{ "secureHeapUsed", "secureHeapUsed", 0 },
        .{ "getRandomValues", "getRandomValues", 1 },
    };
    for (cases) |case| {
        const held = try property(rt, crypto, case[0]);
        try testing.expect(object.is_callable(held));
        try expect_text(rt, try property(rt, held, "name"), case[1]);
        try expect_number(try property(rt, held, "length"), case[2]);
        try testing.expectEqual(held, setup.modules.export_of("node:crypto", case[0]));
    }
    try testing.expect(value_module.is_object(try property(rt, crypto, "constants")));
    const webcrypto = try property(rt, crypto, "webcrypto");
    try testing.expectEqual(webcrypto, test_runtime.lookup(rt, "crypto"));
    const subtle = try property(rt, crypto, "subtle");
    try testing.expectEqual(subtle, try property(rt, webcrypto, "subtle"));
    const module_random = try property(rt, crypto, "getRandomValues");
    try testing.expectEqual(module_random, try property(rt, crypto, "getRandomValues"));
    try testing.expect(module_random != try property(rt, webcrypto, "getRandomValues"));
    // The constants property is enumerable and neither writable nor
    // configurable; the three getters are enumerable, not configurable
    // and hold no setter.
    var descriptor: object.PropertyDescriptor = .{};
    const fields = object.descriptor_field;
    var found = try object.get_own_property(
        rt,
        crypto,
        define.key_of(rt, "constants"),
        &descriptor,
    );
    try testing.expect(found);
    try testing.expect(descriptor.fields & fields.enumerable != 0);
    try testing.expect(descriptor.fields & fields.writable == 0);
    try testing.expect(descriptor.fields & fields.configurable == 0);
    for ([_][]const u8{ "webcrypto", "subtle", "getRandomValues" }) |name| {
        found = try object.get_own_property(rt, crypto, define.key_of(rt, name), &descriptor);
        try testing.expect(found);
        try testing.expect(object.is_accessor_descriptor(&descriptor));
        try testing.expect(descriptor.fields & fields.enumerable != 0);
        try testing.expect(descriptor.fields & fields.configurable == 0);
        try testing.expectEqual(undefined_value, descriptor.setter);
        try expect_text(rt, try property(rt, descriptor.getter, "name"), "get");
    }
    // The prototype methods of the implemented classes, with node's
    // lengths.
    const method_cases = [_]struct { []const u8, []const u8, f64 }{
        .{ "Hash", "copy", 1 },
        .{ "Hash", "update", 2 },
        .{ "Hash", "digest", 1 },
        .{ "Hmac", "update", 2 },
        .{ "Hmac", "digest", 1 },
        .{ "Cipheriv", "update", 3 },
        .{ "Cipheriv", "final", 1 },
        .{ "Cipheriv", "setAutoPadding", 1 },
        .{ "Cipheriv", "getAuthTag", 0 },
        .{ "Cipheriv", "setAAD", 2 },
        .{ "Decipheriv", "update", 3 },
        .{ "Decipheriv", "final", 1 },
        .{ "Decipheriv", "setAutoPadding", 1 },
        .{ "Decipheriv", "setAuthTag", 1 },
        .{ "Decipheriv", "setAAD", 2 },
        .{ "KeyObject", "equals", 1 },
        .{ "KeyObject", "toCryptoKey", 3 },
    };
    for (method_cases) |case| {
        const class = try property(rt, crypto, case[0]);
        const prototype = try property(rt, class, "prototype");
        const held = try property(rt, prototype, case[1]);
        try testing.expect(object.is_callable(held));
        try expect_text(rt, try property(rt, held, "name"), case[1]);
        try expect_number(try property(rt, held, "length"), case[2]);
    }
    const key_class = try property(rt, crypto, "KeyObject");
    const from = try property(rt, key_class, "from");
    try expect_text(rt, try property(rt, from, "name"), "from");
    try expect_number(try property(rt, from, "length"), 1);
    const hmac_prototype = try property(rt, try property(rt, crypto, "Hmac"), "prototype");
    try testing.expectEqual(undefined_value, try property(rt, hmac_prototype, "copy"));
    const cipher_prototype = try property(
        rt,
        try property(rt, crypto, "Cipheriv"),
        "prototype",
    );
    try testing.expectEqual(undefined_value, try property(rt, cipher_prototype, "setAuthTag"));
    const decipher_prototype = try property(
        rt,
        try property(rt, crypto, "Decipheriv"),
        "prototype",
    );
    try testing.expectEqual(undefined_value, try property(rt, decipher_prototype, "getAuthTag"));
    // getFips gives zero and setFips accepts and discards its value, as
    // jsn has no FIPS provider. setEngine accepts the dynamic engine and
    // refuses every other. secureHeapUsed gives node's reading with no
    // secure heap in use, with a null utilization.
    try expect_number(try method(rt, crypto, "getFips", &.{}), 0);
    try testing.expectEqual(
        undefined_value,
        try method(rt, crypto, "setFips", &.{number(1)}),
    );
    try expect_number(try method(rt, crypto, "getFips", &.{}), 0);
    try testing.expectEqual(
        undefined_value,
        try method(rt, crypto, "setEngine", &.{text(rt, "dynamic")}),
    );
    try expect_error(
        rt,
        try outcome_of_method(rt, crypto, "setEngine", &.{text(rt, "bogus")}),
        "Error",
        "ERR_CRYPTO_ENGINE_UNKNOWN",
        "Engine \"bogus\" was not found",
    );
    try expect_error(
        rt,
        try outcome_of_method(rt, crypto, "setEngine", &.{number(1)}),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        "The \"id\" argument must be of type string. Received type number (1)",
    );
    const heap = try method(rt, crypto, "secureHeapUsed", &.{});
    try expect_text_array(
        rt,
        try keys_of(rt, heap),
        &.{ "total", "used", "utilization", "min" },
    );
    try expect_number(try property(rt, heap, "total"), 0);
    try expect_number(try property(rt, heap, "used"), 0);
    try testing.expectEqual(null_value, try property(rt, heap, "utilization"));
    try expect_number(try property(rt, heap, "min"), 2);
}

//
// Checks the operations jsn does not implement yet: each function and
// class constructor throws ERR_NOT_IMPLEMENTED naming itself, the
// prototype methods exist with that behaviour, and Certificate
// constructs an empty instance whose methods throw it.
//
test "unimplemented operations throw ERR_NOT_IMPLEMENTED" {
    var setup: Setup = undefined;
    try setup.init();
    defer setup.deinit();
    const rt = setup.rt;
    const crypto = setup.crypto;
    const function_names = [_][]const u8{
        "argon2",          "argon2Sync",      "checkPrime",    "checkPrimeSync",
        "createDiffieHellman", "createDiffieHellmanGroup", "createECDH", "createMac",
        "createPrivateKey", "createPublicKey", "createSign",   "createVerify",
        "diffieHellman",   "generatePrime",   "generatePrimeSync", "getDiffieHellman",
        "parsePKCS12",     "generateKeyPair", "generateKeyPairSync", "privateDecrypt",
        "privateEncrypt",  "publicDecrypt",   "publicEncrypt", "sign",
        "verify",          "encapsulate",     "decapsulate",
    };
    for (function_names) |name| {
        var message_buffer: [96]u8 = undefined;
        const message = try std.fmt.bufPrint(
            &message_buffer,
            "{s} is not implemented in jsn yet",
            .{name},
        );
        try expect_error(
            rt,
            try outcome_of_method(rt, crypto, name, &.{}),
            "Error",
            "ERR_NOT_IMPLEMENTED",
            message,
        );
    }
    // The classes hold node's prototype methods, and constructing one
    // throws ERR_NOT_IMPLEMENTED naming the class.
    const class_cases = [_]struct { []const u8, []const []const u8 }{
        .{ "DiffieHellman", &.{
            "generateKeys", "computeSecret", "getPrime", "getGenerator",
            "getPublicKey", "getPrivateKey", "setPublicKey", "setPrivateKey",
        } },
        .{ "DiffieHellmanGroup", &.{
            "generateKeys", "computeSecret", "getPrime", "getGenerator",
            "getPublicKey", "getPrivateKey",
        } },
        .{ "ECDH", &.{
            "computeSecret", "setPrivateKey", "setPublicKey", "getPrivateKey",
            "generateKeys", "getPublicKey",
        } },
        .{ "Sign", &.{ "_write", "update", "sign" } },
        .{ "Verify", &.{ "_write", "update", "verify" } },
        .{ "X509Certificate", &.{
            "subject", "issuer", "validFrom", "validTo", "fingerprint",
            "fingerprint256", "serialNumber", "publicKey", "toString",
            "checkHost", "checkEmail", "checkIP", "verify", "toLegacyObject",
        } },
    };
    for (class_cases) |case| {
        const class = try property(rt, crypto, case[0]);
        const prototype = try property(rt, class, "prototype");
        for (case[1]) |method_name| {
            const held = try property(rt, prototype, method_name);
            try testing.expect(object.is_callable(held));
            try expect_text(rt, try property(rt, held, "name"), method_name);
            try expect_error(
                rt,
                outcome_of_call(rt, held, prototype, &.{}),
                "Error",
                "ERR_NOT_IMPLEMENTED",
                null,
            );
        }
        var message_buffer: [96]u8 = undefined;
        const message = try std.fmt.bufPrint(
            &message_buffer,
            "{s} is not implemented in jsn yet",
            .{case[0]},
        );
        try expect_error(
            rt,
            outcome_of_construct(rt, class, &.{}),
            "Error",
            "ERR_NOT_IMPLEMENTED",
            message,
        );
    }
    const ecdh = try property(rt, crypto, "ECDH");
    try expect_error(
        rt,
        try outcome_of_method(rt, ecdh, "convertKey", &.{}),
        "Error",
        "ERR_NOT_IMPLEMENTED",
        "convertKey is not implemented in jsn yet",
    );
    // Certificate constructs as node's does; its static and instance
    // methods throw ERR_NOT_IMPLEMENTED.
    const certificate = try property(rt, crypto, "Certificate");
    const made = switch (outcome_of_construct(rt, certificate, &.{})) {
        .value => |value| value,
        .thrown => return error.TestUnexpectedThrow,
    };
    try testing.expect(try is_instance(rt, made, certificate));
    for ([_][]const u8{ "verifySpkac", "exportPublicKey", "exportChallenge" }) |name| {
        try expect_error(
            rt,
            try outcome_of_method(rt, certificate, name, &.{}),
            "Error",
            "ERR_NOT_IMPLEMENTED",
            null,
        );
        try expect_error(
            rt,
            try outcome_of_method(rt, made, name, &.{}),
            "Error",
            "ERR_NOT_IMPLEMENTED",
            null,
        );
    }
}

//
// Checks getHashes, getCiphers, getCurves and getMacs: node's counts,
// first and last names, names a program looks for and a fresh array on
// every call. Checks getCipherInfo for every implemented cipher, by
// name and by NID, and for names it does not know. Checks the constants
// object: its keys, values, null prototype and defaultCipherList.
//
test "name lists, cipher info and constants match node" {
    var setup: Setup = undefined;
    try setup.init();
    defer setup.deinit();
    const rt = setup.rt;
    const crypto = setup.crypto;
    const list_cases = [_]struct {
        []const u8,
        []const []const u8,
        []const u8,
        []const u8,
        []const u8,
    }{
        .{ "getHashes", &node_crypto.hash_names, "RSA-MD5", "ssl3-sha1", "sha256" },
        .{ "getCiphers", &node_crypto.cipher_names, "aes-128-cbc", "sm4-xts", "aes-256-gcm" },
        .{
            "getCurves",
            &node_crypto.curve_names,
            "Oakley-EC2N-3",
            "wap-wsg-idm-ecid-wtls9",
            "prime256v1",
        },
        .{ "getMacs", &node_crypto.mac_names, "blake2bmac", "siphash", "hmac" },
    };
    for (list_cases) |case| {
        const made = try method(rt, crypto, case[0], &.{});
        try expect_text_array(rt, made, case[1]);
        try expect_text(
            rt,
            try object.get_property(rt, made, object.index_key(0)),
            case[2],
        );
        const includes = try method(rt, made, "includes", &.{text(rt, case[4])});
        try expect_bool(includes, true);
        const missing = try method(rt, made, "includes", &.{text(rt, "bogus")});
        try expect_bool(missing, false);
        const again = try method(rt, crypto, case[0], &.{});
        try testing.expect(made != again);
        _ = try method(rt, made, "push", &.{text(rt, "bogus")});
        try testing.expectEqual(
            @as(u64, case[1].len),
            array_module.length_of(again),
        );
    }
    // Every implemented cipher reports its mode, NID and key length, its
    // block size unless it is a stream cipher and its initial vector
    // length unless it is ECB, by name in any case and by NID.
    for (node_crypto.cipher_infos) |info| {
        const made = try method(rt, crypto, "getCipherInfo", &.{text(rt, info.name)});
        try testing.expect(value_module.is_object(made));
        try testing.expectEqual(
            null_value,
            try object.get_prototype_of(rt, made),
        );
        try expect_text(rt, try property(rt, made, "mode"), info.mode_name);
        try expect_number(try property(rt, made, "nid"), @floatFromInt(info.nid));
        try expect_number(
            try property(rt, made, "keyLength"),
            @floatFromInt(info.key_length),
        );
        if (info.block_size > 0) {
            try expect_number(
                try property(rt, made, "blockSize"),
                @floatFromInt(info.block_size),
            );
        } else {
            try testing.expectEqual(undefined_value, try property(rt, made, "blockSize"));
        }
        if (info.mode == .ecb) {
            try testing.expectEqual(undefined_value, try property(rt, made, "ivLength"));
        } else {
            try expect_number(
                try property(rt, made, "ivLength"),
                @floatFromInt(info.iv_length),
            );
        }
        const by_nid = try method(
            rt,
            crypto,
            "getCipherInfo",
            &.{number(@floatFromInt(info.nid))},
        );
        try expect_number(try property(rt, by_nid, "nid"), @floatFromInt(info.nid));
    }
    const gcm = try method(rt, crypto, "getCipherInfo", &.{text(rt, "AES-256-GCM")});
    try expect_text(rt, try property(rt, gcm, "name"), "id-aes256-gcm");
    try expect_text_array(
        rt,
        try keys_of(rt, gcm),
        &.{ "mode", "name", "nid", "keyLength", "blockSize", "ivLength" },
    );
    const ccm = try method(rt, crypto, "getCipherInfo", &.{text(rt, "aes-128-ccm")});
    try expect_text(rt, try property(rt, ccm, "name"), "id-aes128-ccm");
    const alias = try method(rt, crypto, "getCipherInfo", &.{text(rt, "aes256")});
    try expect_text(rt, try property(rt, alias, "name"), "aes-256-cbc");
    const chacha = try method(rt, crypto, "getCipherInfo", &.{text(rt, "chacha20")});
    try expect_text(rt, try property(rt, chacha, "mode"), "stream");
    try expect_text_array(
        rt,
        try keys_of(rt, chacha),
        &.{ "mode", "name", "nid", "keyLength", "ivLength" },
    );
    const with_options = try method(
        rt,
        crypto,
        "getCipherInfo",
        &.{ text(rt, "aes-256-cbc"), object_of(rt, &.{.{ "keyLength", number(16) }}) },
    );
    try expect_number(try property(rt, with_options, "keyLength"), 32);
    for ([_][]const u8{ "bogus", "aes-256-xts", "aria-128-cbc", "" }) |name| {
        try testing.expectEqual(
            undefined_value,
            try method(rt, crypto, "getCipherInfo", &.{text(rt, name)}),
        );
    }
    try testing.expectEqual(
        undefined_value,
        try method(rt, crypto, "getCipherInfo", &.{number(99999)}),
    );
    try expect_error(
        rt,
        try outcome_of_method(rt, crypto, "getCipherInfo", &.{object.create_plain_object(rt)}),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        null,
    );
    try expect_error(
        rt,
        try outcome_of_method(rt, crypto, "getCipherInfo", &.{}),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        null,
    );
    // The constants object is null-prototype, holds node's keys in
    // node's order with defaultCipherList last, and its values are
    // node's. defaultCipherList gives the core list and discards an
    // assigned value.
    const constants = try property(rt, crypto, "constants");
    try testing.expectEqual(null_value, try object.get_prototype_of(rt, constants));
    const constant_keys = try keys_of(rt, constants);
    try testing.expectEqual(@as(u64, 57), array_module.length_of(constant_keys));
    try expect_text(
        rt,
        try object.get_property(rt, constant_keys, object.index_key(0)),
        "OPENSSL_VERSION_NUMBER",
    );
    try expect_text(
        rt,
        try object.get_property(rt, constant_keys, object.index_key(56)),
        "defaultCipherList",
    );
    const constant_cases = [_]struct { []const u8, f64 }{
        .{ "OPENSSL_VERSION_NUMBER", 810549408 },
        .{ "SSL_OP_ALL", 2147485776 },
        .{ "SSL_OP_NO_SSLv2", 0 },
        .{ "SSL_OP_NO_TLSv1_3", 536870912 },
        .{ "ENGINE_METHOD_RSA", 1 },
        .{ "ENGINE_METHOD_EC", 2048 },
        .{ "ENGINE_METHOD_ALL", 65535 },
        .{ "ENGINE_METHOD_NONE", 0 },
        .{ "DH_CHECK_P_NOT_PRIME", 1 },
        .{ "DH_CHECK_P_NOT_SAFE_PRIME", 2 },
        .{ "RSA_PKCS1_PADDING", 1 },
        .{ "RSA_SSLV23_PADDING", 2 },
        .{ "RSA_NO_PADDING", 3 },
        .{ "RSA_PKCS1_OAEP_PADDING", 4 },
        .{ "RSA_X931_PADDING", 5 },
        .{ "RSA_PKCS1_PSS_PADDING", 6 },
        .{ "RSA_PSS_SALTLEN_DIGEST", -1 },
        .{ "RSA_PSS_SALTLEN_MAX_SIGN", -2 },
        .{ "RSA_PSS_SALTLEN_AUTO", -2 },
        .{ "TLS1_VERSION", 769 },
        .{ "TLS1_1_VERSION", 770 },
        .{ "TLS1_2_VERSION", 771 },
        .{ "TLS1_3_VERSION", 772 },
        .{ "POINT_CONVERSION_COMPRESSED", 2 },
        .{ "POINT_CONVERSION_UNCOMPRESSED", 4 },
        .{ "POINT_CONVERSION_HYBRID", 6 },
    };
    for (constant_cases) |case| {
        try expect_number(try property(rt, constants, case[0]), case[1]);
    }
    const core_list = try property(rt, constants, "defaultCoreCipherList");
    try testing.expect(value_module.is_string(core_list));
    try testing.expect(string.equals(
        rt,
        core_list,
        try property(rt, constants, "defaultCipherList"),
    ));
    const core_words = string.units_of(rt, core_list).latin1.?;
    try testing.expect(
        std.mem.indexOf(u8, core_words, "TLS_AES_256_GCM_SHA384") != null,
    );
    try node_shared.set_property(rt, constants, "defaultCipherList", text(rt, "bogus"));
    try testing.expect(string.equals(
        rt,
        core_list,
        try property(rt, constants, "defaultCipherList"),
    ));
    var descriptor: object.PropertyDescriptor = .{};
    const found = try object.get_own_property(
        rt,
        constants,
        define.key_of(rt, "defaultCipherList"),
        &descriptor,
    );
    try testing.expect(found);
    try testing.expect(object.is_accessor_descriptor(&descriptor));
    try expect_text(rt, try property(rt, descriptor.getter, "name"), "get defaultCipherList");
    try expect_text(rt, try property(rt, descriptor.setter, "name"), "set defaultCipherList");
}

//
// Checks createHash for every implemented algorithm against the known
// digests of "abc" and of no data, the alias names node accepts, and
// shake output lengths.
//
test "createHash gives the known digest for every algorithm" {
    var setup: Setup = undefined;
    try setup.init();
    defer setup.deinit();
    const rt = setup.rt;
    const crypto = setup.crypto;
    // Each case is the algorithm, the digest of "abc" and the digest of
    // no data, in hexadecimal.
    const cases = [_]struct { []const u8, []const u8, []const u8 }{
        .{ "md5", "900150983cd24fb0d6963f7d28e17f72", "d41d8cd98f00b204e9800998ecf8427e" },
        .{
            "sha1",
            "a9993e364706816aba3e25717850c26c9cd0d89d",
            "da39a3ee5e6b4b0d3255bfef95601890afd80709",
        },
        .{
            "sha224",
            "23097d223405d8228642a477bda255b32aadbce4bda0b3f7e36c9da7",
            "d14a028c2a3a2bc9476102bb288234c415a2b01f828ea62ac5b3e42f",
        },
        .{
            "sha256",
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
            "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
        },
        .{
            "sha384",
            "cb00753f45a35e8bb5a03d699ac65007272c32ab0eded1631a8b" ++
                "605a43ff5bed8086072ba1e7cc2358baeca134c825a7",
            "38b060a751ac96384cd9327eb1b1e36a21fdb71114be07434c0c" ++
                "c7bf63f6e1da274edebfe76f65fbd51ad2f14898b95b",
        },
        .{
            "sha512",
            "ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9e" ++
                "eee64b55d39a2192992a274fc1a836ba3c23a3feebbd454d4423" ++
                "643ce80e2a9ac94fa54ca49f",
            "cf83e1357eefb8bdf1542850d66d8007d620e4050b5715dc83f4" ++
                "a921d36ce9ce47d0d13c5d85f2b0ff8318d2877eec2f63b931bd" ++
                "47417a81a538327af927da3e",
        },
        .{
            "sha512-224",
            "4634270f707b6a54daae7530460842e20e37ed265ceee9a43e8924aa",
            "6ed0dd02806fa89e25de060c19d3ac86cabb87d6a0ddd05c333b84f4",
        },
        .{
            "sha512-256",
            "53048e2681941ef99b2e29b76b4c7dabe4c2d0c634fc6d46e0e2f13107e7af23",
            "c672b8d1ef56ed28ab87c3622c5114069bdd3ad7b8f9737498d0c01ecef0967a",
        },
        .{
            "sha3-224",
            "e642824c3f8cf24ad09234ee7d3c766fc9a3a5168d0c94ad73b46fdf",
            "6b4e03423667dbb73b6e15454f0eb1abd4597f9a1b078e3f5b5a6bc7",
        },
        .{
            "sha3-256",
            "3a985da74fe225b2045c172d6bd390bd855f086e3e9d525b46bfe24511431532",
            "a7ffc6f8bf1ed76651c14756a061d662f580ff4de43b49fa82d80a4b80f8434a",
        },
        .{
            "sha3-384",
            "ec01498288516fc926459f58e2c6ad8df9b473cb0fc08c2596da" ++
                "7cf0e49be4b298d88cea927ac7f539f1edf228376d25",
            "0c63a75b845e4f7d01107d852e4c2485c51a50aaaa94fc61995e" ++
                "71bbee983a2ac3713831264adb47fb6bd1e058d5f004",
        },
        .{
            "sha3-512",
            "b751850b1a57168a5693cd924b6b096e08f621827444f70d884f" ++
                "5d0240d2712e10e116e9192af3c91a7ec57647e3934057340b4c" ++
                "f408d5a56592f8274eec53f0",
            "a69f73cca23a9ac5c8b567dc185a756e97c982164fe25859e0d1" ++
                "dcc1475c80a615b2123af1f5f94c11e3e9402c3ac558f500199d" ++
                "95b6d3e301758586281dcd26",
        },
        .{
            "blake2b512",
            "ba80a53f981c4d0d6a2797b69f12f6e94c212f14685ac4b74b12" ++
                "bb6fdbffa2d17d87c5392aab792dc252d5de4533cc9518d38aa8" ++
                "dbf1925ab92386edd4009923",
            "786a02f742015903c6c6fd852552d272912f4740e15847618a86" ++
                "e217f71f5419d25e1031afee585313896444934eb04b903a685b" ++
                "1448b755d56f701afe9be2ce",
        },
        .{
            "blake2s256",
            "508c5e8c327c14e2e1a72ba34eeb452f37458b209ed63a294d999b4c86675982",
            "69217a3079908094e11121d042354a7c1f55b6482ca1a51e1b250dfd1ed0eef9",
        },
        .{
            "ripemd160",
            "8eb208f7e05d987a9b044a8e98c6b087f15a0bfc",
            "9c1185a5c5e9fc54612808977ee8f548b2258d31",
        },
        .{ "shake128", "5881092dd818bf5cf8a3ddb793fbcba7", "7f9c2ba4e88f827d616045507605853e" },
        .{
            "shake256",
            "483366601360a8771c6863080cc4114d8db44530f8f1e1ee4f94ea37e78b5739",
            "46b9dd2b0ba88d13233b3feb743eeb243fcd52ea62b81b82b50c27646ed5762f",
        },
    };
    for (cases) |case| {
        const hash = try method(rt, crypto, "createHash", &.{text(rt, case[0])});
        try testing.expectEqual(hash, try method(rt, hash, "update", &.{text(rt, "abc")}));
        try expect_text(
            rt,
            try method(rt, hash, "digest", &.{text(rt, "hex")}),
            case[1],
        );
        const empty = try method(rt, crypto, "createHash", &.{text(rt, case[0])});
        try expect_text(
            rt,
            try method(rt, empty, "digest", &.{text(rt, "hex")}),
            case[2],
        );
    }
    // The alias names give the algorithm they name, in any case.
    const alias_cases = [_]struct { []const u8, []const u8 }{
        .{ "SHA256", "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad" },
        .{ "sha-256", "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad" },
        .{ "sha2-256", "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad" },
        .{ "RSA-SHA256", "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad" },
        .{
            "sha256WithRSAEncryption",
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
        },
        .{ "sha-1", "a9993e364706816aba3e25717850c26c9cd0d89d" },
        .{ "ssl3-sha1", "a9993e364706816aba3e25717850c26c9cd0d89d" },
        .{ "ripemd", "8eb208f7e05d987a9b044a8e98c6b087f15a0bfc" },
        .{ "rmd160", "8eb208f7e05d987a9b044a8e98c6b087f15a0bfc" },
        .{
            "blake2b-512",
            "ba80a53f981c4d0d6a2797b69f12f6e94c212f14685ac4b74b12" ++
                "bb6fdbffa2d17d87c5392aab792dc252d5de4533cc9518d38aa8" ++
                "dbf1925ab92386edd4009923",
        },
        .{ "shake-128", "5881092dd818bf5cf8a3ddb793fbcba7" },
    };
    for (alias_cases) |case| {
        const hash = try method(rt, crypto, "createHash", &.{text(rt, case[0])});
        _ = try method(rt, hash, "update", &.{text(rt, "abc")});
        try expect_text(rt, try method(rt, hash, "digest", &.{text(rt, "hex")}), case[1]);
    }
    // A shake hash takes an output length; the default lengths are 16
    // and 32 bytes, and a length of zero gives an empty digest.
    const shake = try method(
        rt,
        crypto,
        "createHash",
        &.{ text(rt, "shake128"), object_of(rt, &.{.{ "outputLength", number(32) }}) },
    );
    _ = try method(rt, shake, "update", &.{text(rt, "abc")});
    const shake_digest = try method(rt, shake, "digest", &.{text(rt, "hex")});
    try testing.expectEqual(@as(u32, 64), string.length_of(shake_digest));
    const shake_zero = try method(
        rt,
        crypto,
        "createHash",
        &.{ text(rt, "shake256"), object_of(rt, &.{.{ "outputLength", number(0) }}) },
    );
    try expect_text(rt, try method(rt, shake_zero, "digest", &.{text(rt, "hex")}), "");
    // Data fed in pieces, and in each data form, gives the same digest.
    const pieces = try method(rt, crypto, "createHash", &.{text(rt, "sha256")});
    _ = try method(rt, pieces, "update", &.{text(rt, "a")});
    _ = try method(rt, pieces, "update", &.{try buffer_text(&setup, "b")});
    _ = try method(rt, pieces, "update", &.{try uint8_of(rt, "c")});
    try expect_text(
        rt,
        try method(rt, pieces, "digest", &.{text(rt, "hex")}),
        "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
    );
    const data_view_global = try node_shared.read_global(rt, "DataView");
    const view = try function.construct(
        rt,
        data_view_global,
        &.{try array_buffer_of(rt, "abc")},
        data_view_global,
    );
    const viewed = try method(rt, crypto, "createHash", &.{text(rt, "sha256")});
    _ = try method(rt, viewed, "update", &.{view});
    try expect_text(
        rt,
        try method(rt, viewed, "digest", &.{text(rt, "hex")}),
        "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
    );
}

//
// Checks hash update and digest encodings, copy, the stream form, the
// Hash constructor, the one-shot hash function and the validation
// errors createHash, update and digest give.
//
test "hash encodings, copy, stream form and errors" {
    var setup: Setup = undefined;
    try setup.init();
    defer setup.deinit();
    const rt = setup.rt;
    const crypto = setup.crypto;
    const sha256_abc = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad";
    // Update reads a string in the encoding named.
    const update_cases = [_]struct { []const u8, []const u8, []const u8 }{
        .{ "abc", "utf8", sha256_abc },
        .{ "abc", "utf-8", sha256_abc },
        .{ "616263", "hex", sha256_abc },
        .{ "YWJj", "base64", sha256_abc },
        .{ "YWJj", "base64url", sha256_abc },
        .{ "abc", "latin1", sha256_abc },
        .{ "abc", "binary", sha256_abc },
        .{ "abc", "ascii", sha256_abc },
        .{ "abc", "utf16le", "13e228567e8249fce53337f25d7970de3bd68ab2653424c7b8f9fd05e33caedf" },
        .{ "abc", "ucs2", "13e228567e8249fce53337f25d7970de3bd68ab2653424c7b8f9fd05e33caedf" },
        .{ "abc", "bogus", sha256_abc },
    };
    for (update_cases) |case| {
        const hash = try method(rt, crypto, "createHash", &.{text(rt, "sha256")});
        _ = try method(rt, hash, "update", &.{ text(rt, case[0]), text(rt, case[1]) });
        try expect_text(rt, try method(rt, hash, "digest", &.{text(rt, "hex")}), case[2]);
    }
    const latin1_hash = try method(rt, crypto, "createHash", &.{text(rt, "sha256")});
    _ = try method(
        rt,
        latin1_hash,
        "update",
        &.{ string.string_from_latin1(rt, "\xff"), text(rt, "latin1") },
    );
    try expect_text(
        rt,
        try method(rt, latin1_hash, "digest", &.{text(rt, "hex")}),
        "a8100ae6aa1940d0b663bb31cd466142ebbdbd5187131b92d93818987832eb89",
    );
    // Digest gives a Buffer with no encoding or the buffer encoding, a
    // string in the encoding named, and a Buffer for an encoding it does
    // not know or a non-string encoding.
    const plain = try method(rt, crypto, "createHash", &.{text(rt, "sha256")});
    _ = try method(rt, plain, "update", &.{text(rt, "abc")});
    const plain_digest = try method(rt, plain, "digest", &.{});
    try expect_buffer_length(&setup, plain_digest, 32);
    try expect_hex(&setup, plain_digest, sha256_abc);
    const buffered = try method(rt, crypto, "createHash", &.{text(rt, "sha256")});
    _ = try method(rt, buffered, "update", &.{text(rt, "abc")});
    try expect_hex(
        &setup,
        try method(rt, buffered, "digest", &.{text(rt, "buffer")}),
        sha256_abc,
    );
    const encoded = try method(rt, crypto, "createHash", &.{text(rt, "sha256")});
    _ = try method(rt, encoded, "update", &.{text(rt, "abc")});
    try expect_text(
        rt,
        try method(rt, encoded, "digest", &.{text(rt, "base64")}),
        "ungWv48Bz+pBQUDeXa4iI7ADYaOWF3qctBD/YfIAFa0=",
    );
    const url_encoded = try method(rt, crypto, "createHash", &.{text(rt, "sha256")});
    _ = try method(rt, url_encoded, "update", &.{text(rt, "abc")});
    try expect_text(
        rt,
        try method(rt, url_encoded, "digest", &.{text(rt, "base64url")}),
        "ungWv48Bz-pBQUDeXa4iI7ADYaOWF3qctBD_YfIAFa0",
    );
    const latin1_digest_hash = try method(rt, crypto, "createHash", &.{text(rt, "sha256")});
    _ = try method(rt, latin1_digest_hash, "update", &.{text(rt, "abc")});
    const latin1_digest = try method(rt, latin1_digest_hash, "digest", &.{text(rt, "latin1")});
    try testing.expectEqual(@as(u32, 32), string.length_of(latin1_digest));
    const round_trip = try method(
        rt,
        setup.buffer,
        "from",
        &.{ latin1_digest, text(rt, "latin1") },
    );
    try expect_hex(&setup, round_trip, sha256_abc);
    const unknown = try method(rt, crypto, "createHash", &.{text(rt, "sha256")});
    _ = try method(rt, unknown, "update", &.{text(rt, "abc")});
    try expect_hex(
        &setup,
        try method(rt, unknown, "digest", &.{text(rt, "bogus")}),
        sha256_abc,
    );
    // Copy diverges from the original, and a shake copy takes a new
    // output length.
    const original = try method(rt, crypto, "createHash", &.{text(rt, "sha256")});
    _ = try method(rt, original, "update", &.{text(rt, "ab")});
    const copied = try method(rt, original, "copy", &.{});
    try testing.expect(copied != original);
    _ = try method(rt, original, "update", &.{text(rt, "c")});
    _ = try method(rt, copied, "update", &.{text(rt, "d")});
    try expect_text(rt, try method(rt, original, "digest", &.{text(rt, "hex")}), sha256_abc);
    const abd = try method(rt, crypto, "hash", &.{ text(rt, "sha256"), text(rt, "abd") });
    try testing.expect(string.equals(
        rt,
        abd,
        try method(rt, copied, "digest", &.{text(rt, "hex")}),
    ));
    const shake = try method(rt, crypto, "createHash", &.{text(rt, "shake128")});
    _ = try method(rt, shake, "update", &.{text(rt, "abc")});
    const shake_copy = try method(
        rt,
        shake,
        "copy",
        &.{object_of(rt, &.{.{ "outputLength", number(8) }})},
    );
    try expect_text(
        rt,
        try method(rt, shake_copy, "digest", &.{text(rt, "hex")}),
        "5881092dd818bf5c",
    );
    try expect_text(
        rt,
        try method(rt, shake, "digest", &.{text(rt, "hex")}),
        "5881092dd818bf5cf8a3ddb793fbcba7",
    );
    // After digest, update, digest and copy throw ERR_CRYPTO_HASH_FINALIZED.
    const finished = try method(rt, crypto, "createHash", &.{text(rt, "sha256")});
    _ = try method(rt, finished, "digest", &.{text(rt, "hex")});
    for ([_][]const u8{ "update", "digest", "copy" }) |name| {
        try expect_error(
            rt,
            try outcome_of_method(rt, finished, name, &.{text(rt, "x")}),
            "Error",
            "ERR_CRYPTO_HASH_FINALIZED",
            "Digest already called",
        );
    }
    // The Hash constructor gives the same instance createHash gives, an
    // instance of Hash and of Transform, holding its options.
    const hash_class = try property(rt, crypto, "Hash");
    const constructed = switch (outcome_of_construct(rt, hash_class, &.{text(rt, "sha256")})) {
        .value => |value| value,
        .thrown => return error.TestUnexpectedThrow,
    };
    try testing.expect(try is_instance(rt, constructed, hash_class));
    const transform = setup.modules.export_of("node:stream", "Transform");
    try testing.expect(try is_instance(rt, constructed, transform));
    try testing.expect(value_module.is_object(try property(rt, constructed, "_options")));
    _ = try method(rt, constructed, "update", &.{text(rt, "abc")});
    try expect_text(rt, try method(rt, constructed, "digest", &.{text(rt, "hex")}), sha256_abc);
    // The stream form: write, end and read give the digest.
    const streamed = try method(rt, crypto, "createHash", &.{text(rt, "sha256")});
    _ = try method(rt, streamed, "write", &.{text(rt, "ab")});
    _ = try method(rt, streamed, "end", &.{text(rt, "c")});
    try drain(rt);
    const read_back = try method(rt, streamed, "read", &.{});
    try expect_hex(&setup, read_back, sha256_abc);
    // The one-shot hash function gives hexadecimal by default, a Buffer
    // for the buffer encoding and a string in the encoding named.
    try expect_text(
        rt,
        try method(rt, crypto, "hash", &.{ text(rt, "sha256"), text(rt, "abc") }),
        sha256_abc,
    );
    try expect_hex(
        &setup,
        try method(
            rt,
            crypto,
            "hash",
            &.{ text(rt, "sha256"), try buffer_text(&setup, "abc"), text(rt, "buffer") },
        ),
        sha256_abc,
    );
    try expect_text(
        rt,
        try method(
            rt,
            crypto,
            "hash",
            &.{ text(rt, "sha1"), text(rt, "abc"), text(rt, "base64") },
        ),
        "qZk+NkcGgWq6PiVxeFDCbJzQ2J0=",
    );
    try expect_error(
        rt,
        try outcome_of_method(rt, crypto, "hash", &.{ text(rt, "bogus"), text(rt, "abc") }),
        "Error",
        "",
        "Digest method bogus is not supported",
    );
    try expect_error(
        rt,
        try outcome_of_method(
            rt,
            crypto,
            "hash",
            &.{ text(rt, "sha256"), text(rt, "abc"), text(rt, "bogus") },
        ),
        "TypeError",
        "ERR_INVALID_ARG_VALUE",
        null,
    );
    try expect_error(
        rt,
        try outcome_of_method(rt, crypto, "hash", &.{ number(1), text(rt, "abc") }),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        null,
    );
    try expect_error(
        rt,
        try outcome_of_method(rt, crypto, "hash", &.{ text(rt, "sha256"), number(1) }),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        null,
    );
    // createHash validation: an unknown name, a listed name jsn does not
    // implement and a non-string give node's errors, as do a bad output
    // length and update data of the wrong type.
    for ([_][]const u8{ "bogus", "sm3", "keccak-256", "md5-sha1", "sha256-192", "" }) |name| {
        try expect_error(
            rt,
            try outcome_of_method(rt, crypto, "createHash", &.{text(rt, name)}),
            "Error",
            "",
            "Digest method not supported",
        );
    }
    try expect_error(
        rt,
        try outcome_of_method(rt, crypto, "createHash", &.{number(1)}),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        "The \"algorithm\" argument must be of type string. Received type number (1)",
    );
    try expect_error(
        rt,
        try outcome_of_method(rt, crypto, "createHash", &.{}),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        null,
    );
    try expect_error(
        rt,
        try outcome_of_method(
            rt,
            crypto,
            "createHash",
            &.{ text(rt, "sha256"), object_of(rt, &.{.{ "outputLength", number(16) }}) },
        ),
        "Error",
        "ERR_OSSL_EVP_NOT_XOF_OR_INVALID_LENGTH",
        null,
    );
    try expect_error(
        rt,
        try outcome_of_method(
            rt,
            crypto,
            "createHash",
            &.{ text(rt, "shake128"), object_of(rt, &.{.{ "outputLength", number(-1) }}) },
        ),
        "RangeError",
        "ERR_OUT_OF_RANGE",
        null,
    );
    try expect_error(
        rt,
        try outcome_of_method(
            rt,
            crypto,
            "createHash",
            &.{ text(rt, "shake128"), object_of(rt, &.{.{ "outputLength", text(rt, "x") }}) },
        ),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        null,
    );
    const updating = try method(rt, crypto, "createHash", &.{text(rt, "sha256")});
    for ([_]Value{ number(1), null_value, undefined_value, object.create_plain_object(rt) }) |bad| {
        try expect_error(
            rt,
            try outcome_of_method(rt, updating, "update", &.{bad}),
            "TypeError",
            "ERR_INVALID_ARG_TYPE",
            null,
        );
    }
    try expect_error(
        rt,
        try outcome_of_method(
            rt,
            updating,
            "update",
            &.{try array_buffer_of(rt, "abc")},
        ),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        null,
    );
    // A method called on a value that is not a Hash throws
    // ERR_INVALID_THIS.
    const update = try property(
        rt,
        try property(rt, hash_class, "prototype"),
        "update",
    );
    try expect_error(
        rt,
        outcome_of_call(rt, update, object.create_plain_object(rt), &.{text(rt, "abc")}),
        "TypeError",
        "ERR_INVALID_THIS",
        null,
    );
}

//
// Checks createHmac against known values for several algorithms, the
// key forms it takes, update and digest encodings, a second digest, the
// Hmac constructor and its validation errors.
//
test "createHmac gives the known values and validates its arguments" {
    var setup: Setup = undefined;
    try setup.init();
    defer setup.deinit();
    const rt = setup.rt;
    const crypto = setup.crypto;
    // Each case is the algorithm and the HMAC of "message" under the key
    // "key", in hexadecimal.
    const cases = [_]struct { []const u8, []const u8 }{
        .{ "md5", "4e4748e62b463521f6775fbf921234b5" },
        .{ "sha1", "2088df74d5f2146b48146caf4965377e9d0be3a4" },
        .{ "sha256", "6e9ef29b75fffc5b7abae527d58fdadb2fe42e7219011976917343065f58ed4a" },
        .{
            "sha512",
            "e477384d7ca229dd1426e64b63ebf2d36ebd6d7e669a6735424e" ++
                "72ea6c01d3f8b56eb39c36d8232f5427999b8d1a3f9cd1128fc6" ++
                "9f4d75b434216810fa367e98",
        },
        .{ "sha3-256", "0f43852a24d5597a8200312a95993991581679d63264f1b1ad4b5ccac7fe8ba4" },
        .{
            "blake2b512",
            "04e9ada930688cde75eec939782eed653073dd621d7643f81370" ++
                "2976257cf037d325b50eedd417c01b6ad1f978fbe2980a93d27d" ++
                "854044e8626df6fa279d6680",
        },
    };
    for (cases) |case| {
        const hmac = try method(
            rt,
            crypto,
            "createHmac",
            &.{ text(rt, case[0]), text(rt, "key") },
        );
        try testing.expectEqual(hmac, try method(rt, hmac, "update", &.{text(rt, "message")}));
        try expect_text(rt, try method(rt, hmac, "digest", &.{text(rt, "hex")}), case[1]);
    }
    const sha256_hmac = "6e9ef29b75fffc5b7abae527d58fdadb2fe42e7219011976917343065f58ed4a";
    // The key may be a Buffer, a TypedArray, an ArrayBuffer or a secret
    // KeyObject, and the data may be fed in pieces in an encoding.
    const key_forms = [_]Value{
        try buffer_text(&setup, "key"),
        try uint8_of(rt, "key"),
        try array_buffer_of(rt, "key"),
        try method(rt, crypto, "createSecretKey", &.{try buffer_text(&setup, "key")}),
    };
    for (key_forms) |key| {
        const hmac = try method(rt, crypto, "createHmac", &.{ text(rt, "sha256"), key });
        _ = try method(rt, hmac, "update", &.{text(rt, "mess")});
        _ = try method(rt, hmac, "update", &.{ text(rt, "616765"), text(rt, "hex") });
        try expect_text(rt, try method(rt, hmac, "digest", &.{text(rt, "hex")}), sha256_hmac);
    }
    // An empty key and empty data, and a key longer than the block
    // length, give their known values.
    const empty = try method(rt, crypto, "createHmac", &.{ text(rt, "sha256"), text(rt, "") });
    try expect_text(
        rt,
        try method(rt, empty, "digest", &.{text(rt, "hex")}),
        "b613679a0814d9ec772f95d778c35fc5ff1697c493715653c6c712144292c5ad",
    );
    const long_key = try method(
        rt,
        crypto,
        "createHmac",
        &.{ text(rt, "sha256"), try buffer_alloc(&setup, 100, 0xaa) },
    );
    _ = try method(rt, long_key, "update", &.{text(rt, "message")});
    try expect_text(
        rt,
        try method(rt, long_key, "digest", &.{text(rt, "hex")}),
        "056a1c3c9eba051ecccfdb03927b9447a53c0d38e3f8e3d3a3d5bcae95ec9415",
    );
    // Digest encodings match the hash ones, and a second digest gives an
    // empty Buffer or an empty string, as node's does.
    const encoded = try method(rt, crypto, "createHmac", &.{ text(rt, "sha256"), text(rt, "key") });
    _ = try method(rt, encoded, "update", &.{text(rt, "message")});
    const digest = try method(rt, encoded, "digest", &.{});
    try expect_buffer_length(&setup, digest, 32);
    try expect_hex(&setup, digest, sha256_hmac);
    try expect_buffer_length(&setup, try method(rt, encoded, "digest", &.{}), 0);
    try expect_text(rt, try method(rt, encoded, "digest", &.{text(rt, "hex")}), "");
    try expect_error(
        rt,
        try outcome_of_method(rt, encoded, "update", &.{text(rt, "x")}),
        "Error",
        "ERR_CRYPTO_HASH_FINALIZED",
        "Digest already called",
    );
    // The Hmac constructor gives the same instance createHmac gives.
    const hmac_class = try property(rt, crypto, "Hmac");
    const constructed = switch (outcome_of_construct(
        rt,
        hmac_class,
        &.{ text(rt, "sha256"), text(rt, "key") },
    )) {
        .value => |value| value,
        .thrown => return error.TestUnexpectedThrow,
    };
    try testing.expect(try is_instance(rt, constructed, hmac_class));
    _ = try method(rt, constructed, "update", &.{text(rt, "message")});
    try expect_text(rt, try method(rt, constructed, "digest", &.{text(rt, "hex")}), sha256_hmac);
    // Validation: an unknown or shake algorithm and a key of the wrong
    // type give node's errors.
    try expect_error(
        rt,
        try outcome_of_method(rt, crypto, "createHmac", &.{ text(rt, "bogus"), text(rt, "key") }),
        "TypeError",
        "ERR_CRYPTO_INVALID_DIGEST",
        "Invalid digest: bogus",
    );
    try expect_error(
        rt,
        try outcome_of_method(rt, crypto, "createHmac", &.{ text(rt, "shake128"), text(rt,
            "key") }),
        "TypeError",
        "ERR_CRYPTO_INVALID_DIGEST",
        "Invalid digest",
    );
    try expect_error(
        rt,
        try outcome_of_method(rt, crypto, "createHmac", &.{ number(1), text(rt, "key") }),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        null,
    );
    try expect_error(
        rt,
        try outcome_of_method(rt, crypto, "createHmac", &.{ text(rt, "sha256"), number(1) }),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        null,
    );
    try expect_error(
        rt,
        try outcome_of_method(rt, crypto, "createHmac", &.{text(rt, "sha256")}),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        null,
    );
}

//
// Checks every implemented cipher: encrypting "secret text" under a key
// of 7 bytes and an initial vector of 3 bytes, with "header" as the
// associated data of the authenticated modes, gives the known
// ciphertext and tag, and decrypting it gives the text back.
//
test "every implemented cipher encrypts and decrypts" {
    var setup: Setup = undefined;
    try setup.init();
    defer setup.deinit();
    const rt = setup.rt;
    const crypto = setup.crypto;
    // Each case is the cipher name, the key length, the initial vector
    // length (zero for ECB), the ciphertext and the authentication tag
    // (empty for a mode with no tag), in hexadecimal.
    const cases = [_]struct { []const u8, f64, f64, []const u8, []const u8 }{
        .{ "aes-128-cbc", 16, 16, "4c79d6b77050f194928615756067b621", "" },
        .{ "aes-128-ccm", 16, 12, "3d244c9c9348321d40d470", "890c25403b558506c8bbaedffdca3919" },
        .{ "aes-128-cfb", 16, 16, "f399fc1d26dfe74daee877", "" },
        .{ "aes-128-cfb1", 16, 16, "a1f15f52afe9c7ce91109f", "" },
        .{ "aes-128-cfb8", 16, 16, "f349bfeccabb4eff7d934b", "" },
        .{ "aes-128-ctr", 16, 16, "f399fc1d26dfe74daee877", "" },
        .{ "aes-128-ecb", 16, 0, "350b376f7799f7a874b10dee572b3f33", "" },
        .{ "aes-128-gcm", 16, 12, "8902599f65c63077233be6", "cada7a736325e77175efbf40821b5528" },
        .{ "aes-128-ofb", 16, 16, "f399fc1d26dfe74daee877", "" },
        .{ "aes-192-cbc", 24, 16, "466babef858b75a2c92d72be9f9e8555", "" },
        .{ "aes-192-ccm", 24, 12, "f0f725ca26c4fe1c8af0f7", "0d8d1d831822aa20d2b3a574094fa21c" },
        .{ "aes-192-cfb", 24, 16, "e0939d8ae1f6e7e46b817f", "" },
        .{ "aes-192-cfb1", 24, 16, "c5925aff7f6445e2159126", "" },
        .{ "aes-192-cfb8", 24, 16, "e0e35e399d986afc582c1a", "" },
        .{ "aes-192-ctr", 24, 16, "e0939d8ae1f6e7e46b817f", "" },
        .{ "aes-192-ecb", 24, 0, "7c178d75eca776ac48b438487e9a0dd3", "" },
        .{ "aes-192-gcm", 24, 12, "984b6fceee18bcabe704d8", "2077961a7b1534428dd61ac99ed35220" },
        .{ "aes-192-ofb", 24, 16, "e0939d8ae1f6e7e46b817f", "" },
        .{ "aes-256-cbc", 32, 16, "aef564c7bd81cda33e0ecd097da8b787", "" },
        .{ "aes-256-ccm", 32, 12, "5e70858914700b51a3226d", "49b64f89f2918c14d29a693d7fd6ca00" },
        .{ "aes-256-cfb", 32, 16, "0fe913ee79c5bda7c8f083", "" },
        .{ "aes-256-cfb1", 32, 16, "19d48d5ae8d2e58d8a4799", "" },
        .{ "aes-256-cfb8", 32, 16, "0fbfb760e8e9739aecc325", "" },
        .{ "aes-256-ctr", 32, 16, "0fe913ee79c5bda7c8f083", "" },
        .{ "aes-256-ecb", 32, 0, "f26ad59e8d37eb2f1e761de513a30cfd", "" },
        .{ "aes-256-gcm", 32, 12, "569bc0713f5c7e361f3837", "781550dd4789068bb65cccb1f25b7c59" },
        .{ "aes-256-ofb", 32, 16, "0fe913ee79c5bda7c8f083", "" },
        .{ "aes128", 16, 16, "4c79d6b77050f194928615756067b621", "" },
        .{ "aes192", 24, 16, "466babef858b75a2c92d72be9f9e8555", "" },
        .{ "aes256", 32, 16, "aef564c7bd81cda33e0ecd097da8b787", "" },
        .{ "chacha20", 32, 16, "322bd79d2eb008f396df4b", "" },
        .{
            "chacha20-poly1305",
            32,
            12,
            "98c32e15f3e0788d3c43e5",
            "89a33e4113de5e6fc424089d3df74f62",
        },
    };
    try testing.expectEqual(node_crypto.cipher_infos.len, cases.len);
    for (cases) |case| {
        const key = try buffer_alloc(&setup, case[1], 7);
        var iv = null_value;
        if (case[2] > 0) {
            iv = try buffer_alloc(&setup, case[2], 3);
        }
        var options = undefined_value;
        if (std.mem.indexOf(u8, case[0], "ccm") != null) {
            options = object_of(rt, &.{.{ "authTagLength", number(16) }});
        }
        const cipher = try method(
            rt,
            crypto,
            "createCipheriv",
            &.{ text(rt, case[0]), key, iv, options },
        );
        if (case[4].len > 0) {
            var aad_options = undefined_value;
            if (std.mem.indexOf(u8, case[0], "ccm") != null) {
                aad_options = object_of(rt, &.{.{ "plaintextLength", number(11) }});
            }
            try testing.expectEqual(
                cipher,
                try method(
                    rt,
                    cipher,
                    "setAAD",
                    &.{ try buffer_text(&setup, "header"), aad_options },
                ),
            );
        }
        const first = try method(rt, cipher, "update", &.{text(rt, "secret ")});
        const second = try method(rt, cipher, "update", &.{text(rt, "text")});
        const last = try method(rt, cipher, "final", &.{});
        const joined = try method(
            rt,
            setup.buffer,
            "concat",
            &.{array_of(rt, &.{ first, second, last })},
        );
        try expect_hex(&setup, joined, case[3]);
        var tag = undefined_value;
        if (case[4].len > 0) {
            tag = try method(rt, cipher, "getAuthTag", &.{});
            try expect_hex(&setup, tag, case[4]);
        }
        const decipher = try method(
            rt,
            crypto,
            "createDecipheriv",
            &.{ text(rt, case[0]), key, iv, options },
        );
        if (case[4].len > 0) {
            var aad_options = undefined_value;
            if (std.mem.indexOf(u8, case[0], "ccm") != null) {
                aad_options = object_of(rt, &.{.{ "plaintextLength", number(11) }});
            }
            _ = try method(
                rt,
                decipher,
                "setAAD",
                &.{ try buffer_text(&setup, "header"), aad_options },
            );
            try testing.expectEqual(
                decipher,
                try method(rt, decipher, "setAuthTag", &.{tag}),
            );
        }
        const opened_first = try method(rt, decipher, "update", &.{joined});
        const opened_last = try method(rt, decipher, "final", &.{});
        const opened = try method(
            rt,
            setup.buffer,
            "concat",
            &.{array_of(rt, &.{ opened_first, opened_last })},
        );
        try expect_buffer_text(&setup, opened, "secret text");
    }
}

//
// Checks cipher encodings, padding, authentication tags and associated
// data, the Cipheriv and Decipheriv constructors, the stream form and
// the validation errors createCipheriv and createDecipheriv give.
//
test "cipher encodings, padding, tags and errors" {
    var setup: Setup = undefined;
    try setup.init();
    defer setup.deinit();
    const rt = setup.rt;
    const crypto = setup.crypto;
    const key = try buffer_alloc(&setup, 32, 7);
    const iv = try buffer_alloc(&setup, 16, 3);
    const iv12 = try buffer_alloc(&setup, 12, 3);
    // Update and final give strings in the output encoding named, and a
    // string input takes an input encoding before the output encoding.
    const cipher = try method(rt, crypto, "createCipheriv", &.{ text(rt, "aes-256-cbc"), key, iv });
    const first = try method(
        rt,
        cipher,
        "update",
        &.{ text(rt, "secret text"), text(rt, "utf8"), text(rt, "hex") },
    );
    const last = try method(rt, cipher, "final", &.{text(rt, "hex")});
    var joined_buffer: [64]u8 = undefined;
    const first_units = string.units_of(rt, first).latin1.?;
    const last_units = string.units_of(rt, last).latin1.?;
    @memcpy(joined_buffer[0..first_units.len], first_units);
    @memcpy(joined_buffer[first_units.len..][0..last_units.len], last_units);
    try testing.expectEqualStrings(
        "aef564c7bd81cda33e0ecd097da8b787",
        joined_buffer[0 .. first_units.len + last_units.len],
    );
    const decipher = try method(
        rt,
        crypto,
        "createDecipheriv",
        &.{ text(rt, "aes-256-cbc"), key, iv },
    );
    const opened = try method(
        rt,
        decipher,
        "update",
        &.{ text(rt, "aef564c7bd81cda33e0ecd097da8b787"), text(rt, "hex"), text(rt, "utf8") },
    );
    const opened_last = try method(rt, decipher, "final", &.{text(rt, "utf8")});
    const opened_units = string.units_of(rt, opened).latin1.?;
    const opened_last_units = string.units_of(rt, opened_last).latin1.?;
    @memcpy(joined_buffer[0..opened_units.len], opened_units);
    @memcpy(joined_buffer[opened_units.len..][0..opened_last_units.len], opened_last_units);
    try testing.expectEqualStrings(
        "secret text",
        joined_buffer[0 .. opened_units.len + opened_last_units.len],
    );
    // The key and initial vector may be strings, TypedArrays or a secret
    // KeyObject.
    const string_key = try method(
        rt,
        crypto,
        "createCipheriv",
        &.{ text(rt, "aes-128-cbc"), text(rt, "0123456789abcdef"), text(rt, "0123456789abcdef") },
    );
    _ = try method(rt, string_key, "update", &.{text(rt, "secret text")});
    _ = try method(rt, string_key, "final", &.{});
    const key_object = try method(rt, crypto, "createSecretKey", &.{key});
    const object_key = try method(
        rt,
        crypto,
        "createCipheriv",
        &.{ text(rt, "aes-256-ctr"), key_object, try uint8_alloc(rt, 16, 3) },
    );
    const object_out = try method(rt, object_key, "update", &.{text(rt, "secret text")});
    _ = try method(rt, object_key, "final", &.{});
    try expect_hex(&setup, object_out, "0fe913ee79c5bda7c8f083");
    // With padding off, a whole block encrypts to a whole block and
    // decrypts back; setAutoPadding returns the stream.
    const no_padding = try method(
        rt,
        crypto,
        "createCipheriv",
        &.{ text(rt, "aes-128-ecb"), try buffer_alloc(&setup, 16, 1), null_value },
    );
    try testing.expectEqual(
        no_padding,
        try method(rt, no_padding, "setAutoPadding", &.{value_module.false_value}),
    );
    const block_first = try method(rt, no_padding, "update", &.{try buffer_alloc(&setup, 16, 2)});
    const block_last = try method(rt, no_padding, "final", &.{});
    try expect_buffer_length(&setup, block_last, 0);
    const block_open = try method(
        rt,
        crypto,
        "createDecipheriv",
        &.{ text(rt, "aes-128-ecb"), try buffer_alloc(&setup, 16, 1), null_value },
    );
    _ = try method(rt, block_open, "setAutoPadding", &.{value_module.false_value});
    const block_plain = try method(rt, block_open, "update", &.{block_first});
    _ = try method(rt, block_open, "final", &.{});
    try expect_hex(&setup, block_plain, "02020202020202020202020202020202");
    // Bad padding and a short final block give node's errors.
    const bad_padding = try method(
        rt,
        crypto,
        "createDecipheriv",
        &.{ text(rt, "aes-256-cbc"), key, iv },
    );
    _ = try method(
        rt,
        bad_padding,
        "update",
        &.{try method(
            rt,
            setup.buffer,
            "from",
            &.{ text(rt, "aef564c7bd81cda33e0ecd097da8b788"), text(rt, "hex") },
        )},
    );
    try expect_error(
        rt,
        try outcome_of_method(rt, bad_padding, "final", &.{}),
        "Error",
        "ERR_OSSL_BAD_DECRYPT",
        null,
    );
    const short_block = try method(
        rt,
        crypto,
        "createDecipheriv",
        &.{ text(rt, "aes-256-cbc"), key, iv },
    );
    _ = try method(rt, short_block, "update", &.{try buffer_alloc(&setup, 15, 1)});
    try expect_error(
        rt,
        try outcome_of_method(rt, short_block, "final", &.{}),
        "Error",
        "ERR_OSSL_WRONG_FINAL_BLOCK_LENGTH",
        null,
    );
    // An authentication tag of the length the option names, and the
    // errors around tags and associated data.
    const short_tag_options = object_of(rt, &.{.{ "authTagLength", number(8) }});
    const gcm = try method(
        rt,
        crypto,
        "createCipheriv",
        &.{ text(rt, "aes-256-gcm"), key, iv12, short_tag_options },
    );
    try expect_error(
        rt,
        try outcome_of_method(rt, gcm, "getAuthTag", &.{}),
        "Error",
        "ERR_CRYPTO_INVALID_STATE",
        "Invalid state for operation getAuthTag",
    );
    const sealed = try method(rt, gcm, "update", &.{text(rt, "secret text")});
    _ = try method(rt, gcm, "final", &.{});
    const tag = try method(rt, gcm, "getAuthTag", &.{});
    try expect_buffer_length(&setup, tag, 8);
    try expect_hex(&setup, tag, "4b1055300a0929a4");
    const gcm_open = try method(
        rt,
        crypto,
        "createDecipheriv",
        &.{ text(rt, "aes-256-gcm"), key, iv12, short_tag_options },
    );
    _ = try method(rt, gcm_open, "setAuthTag", &.{tag});
    const gcm_plain = try method(rt, gcm_open, "update", &.{sealed});
    _ = try method(rt, gcm_open, "final", &.{});
    try expect_buffer_text(&setup, gcm_plain, "secret text");
    const wrong_tag = try method(
        rt,
        crypto,
        "createDecipheriv",
        &.{ text(rt, "aes-256-gcm"), key, iv12 },
    );
    _ = try method(rt, wrong_tag, "setAuthTag", &.{try buffer_alloc(&setup, 16, 0)});
    _ = try method(rt, wrong_tag, "update", &.{sealed});
    try expect_error(
        rt,
        try outcome_of_method(rt, wrong_tag, "final", &.{}),
        "Error",
        "",
        "Unsupported state or unable to authenticate data",
    );
    const wrong_aad = try method(
        rt,
        crypto,
        "createDecipheriv",
        &.{ text(rt, "aes-256-gcm"), key, iv12 },
    );
    _ = try method(rt, wrong_aad, "setAAD", &.{try buffer_text(&setup, "other")});
    _ = try method(
        rt,
        wrong_aad,
        "setAuthTag",
        &.{try method(
            rt,
            setup.buffer,
            "from",
            &.{ text(rt, "4b1055300a0929a4b74a1d82a6de4413"), text(rt, "hex") },
        )},
    );
    _ = try method(rt, wrong_aad, "update", &.{sealed});
    try expect_error(
        rt,
        try outcome_of_method(rt, wrong_aad, "final", &.{}),
        "Error",
        "",
        "Unsupported state or unable to authenticate data",
    );
    const tag_length = try method(
        rt,
        crypto,
        "createDecipheriv",
        &.{ text(rt, "aes-256-gcm"), key, iv12 },
    );
    try expect_error(
        rt,
        try outcome_of_method(rt, tag_length, "setAuthTag", &.{try buffer_alloc(&setup, 8, 0)}),
        "TypeError",
        "ERR_CRYPTO_INVALID_AUTH_TAG",
        "Invalid authentication tag length: 8",
    );
    const late_aad = try method(rt, crypto, "createCipheriv", &.{ text(rt, "aes-256-gcm"), key,
        iv12 });
    _ = try method(rt, late_aad, "update", &.{text(rt, "x")});
    try expect_error(
        rt,
        try outcome_of_method(rt, late_aad, "setAAD", &.{try buffer_text(&setup, "header")}),
        "Error",
        "ERR_CRYPTO_INVALID_STATE",
        "Invalid state for operation setAAD",
    );
    const cbc_aad = try method(rt, crypto, "createCipheriv", &.{ text(rt, "aes-256-cbc"), key,
        iv });
    try expect_error(
        rt,
        try outcome_of_method(rt, cbc_aad, "setAAD", &.{try buffer_text(&setup, "header")}),
        "Error",
        "ERR_CRYPTO_INVALID_STATE",
        null,
    );
    _ = try method(rt, cbc_aad, "update", &.{text(rt, "secret text")});
    _ = try method(rt, cbc_aad, "final", &.{});
    try expect_error(
        rt,
        try outcome_of_method(rt, cbc_aad, "getAuthTag", &.{}),
        "Error",
        "ERR_CRYPTO_INVALID_STATE",
        null,
    );
    try expect_error(
        rt,
        try outcome_of_method(rt, cbc_aad, "final", &.{}),
        "Error",
        "ERR_CRYPTO_INVALID_STATE",
        "Invalid state",
    );
    try expect_error(
        rt,
        try outcome_of_method(rt, cbc_aad, "update", &.{text(rt, "x")}),
        "Error",
        "",
        "Trying to add data in unsupported state",
    );
    // CCM needs an authTagLength option, and a plaintextLength with
    // associated data.
    const ccm_no_length = try method(
        rt,
        crypto,
        "createCipheriv",
        &.{ text(rt, "aes-256-ccm"), key, iv12 },
    );
    _ = try method(rt, ccm_no_length, "update", &.{text(rt, "secret text")});
    try expect_error(
        rt,
        try outcome_of_method(rt, ccm_no_length, "final", &.{}),
        "TypeError",
        "ERR_CRYPTO_INVALID_AUTH_TAG",
        "authTagLength required for aes-256-ccm",
    );
    const ccm_aad = try method(
        rt,
        crypto,
        "createCipheriv",
        &.{ text(rt, "aes-256-ccm"), key, iv12, object_of(rt, &.{.{ "authTagLength",
            number(16) }}) },
    );
    try expect_error(
        rt,
        try outcome_of_method(rt, ccm_aad, "setAAD", &.{try buffer_text(&setup, "header")}),
        "TypeError",
        "ERR_MISSING_ARGS",
        "options.plaintextLength required for CCM mode with AAD",
    );
    // GCM takes an initial vector of another length; CCM takes 7 to 13.
    const gcm_long_iv = try method(
        rt,
        crypto,
        "createCipheriv",
        &.{ text(rt, "aes-256-gcm"), key, iv },
    );
    const gcm_sealed = try method(rt, gcm_long_iv, "update", &.{text(rt, "secret text")});
    _ = try method(rt, gcm_long_iv, "final", &.{});
    const gcm_tag = try method(rt, gcm_long_iv, "getAuthTag", &.{});
    const gcm_reopen = try method(
        rt,
        crypto,
        "createDecipheriv",
        &.{ text(rt, "aes-256-gcm"), key, iv },
    );
    _ = try method(rt, gcm_reopen, "setAuthTag", &.{gcm_tag});
    try expect_buffer_text(
        &setup,
        try method(rt, gcm_reopen, "update", &.{gcm_sealed}),
        "secret text",
    );
    _ = try method(rt, gcm_reopen, "final", &.{});
    // The constructors give the same instances, instances of Transform
    // holding a null _decoder and their options.
    const cipher_class = try property(rt, crypto, "Cipheriv");
    const constructed = switch (outcome_of_construct(
        rt,
        cipher_class,
        &.{ text(rt, "aes-256-ctr"), key, iv },
    )) {
        .value => |value| value,
        .thrown => return error.TestUnexpectedThrow,
    };
    try testing.expect(try is_instance(rt, constructed, cipher_class));
    const transform = setup.modules.export_of("node:stream", "Transform");
    try testing.expect(try is_instance(rt, constructed, transform));
    try testing.expectEqual(null_value, try property(rt, constructed, "_decoder"));
    try testing.expect(value_module.is_object(try property(rt, constructed, "_options")));
    const decipher_class = try property(rt, crypto, "Decipheriv");
    const constructed_decipher = switch (outcome_of_construct(
        rt,
        decipher_class,
        &.{ text(rt, "aes-256-ctr"), key, iv },
    )) {
        .value => |value| value,
        .thrown => return error.TestUnexpectedThrow,
    };
    try testing.expect(try is_instance(rt, constructed_decipher, decipher_class));
    // The stream form: write, end and read give the ciphertext.
    const streamed = try method(rt, crypto, "createCipheriv", &.{ text(rt, "aes-256-ctr"), key,
        iv });
    _ = try method(rt, streamed, "write", &.{text(rt, "secret text")});
    _ = try method(rt, streamed, "end", &.{});
    try drain(rt);
    try expect_hex(&setup, try method(rt, streamed, "read", &.{}), "0fe913ee79c5bda7c8f083");
    // Validation: unknown and unimplemented ciphers, key and initial
    // vector lengths and types, and a bad authTagLength.
    try expect_error(
        rt,
        try outcome_of_method(rt, crypto, "createCipheriv", &.{ text(rt, "bogus"), key, iv }),
        "Error",
        "ERR_CRYPTO_UNKNOWN_CIPHER",
        "Unknown cipher",
    );
    for ([_][]const u8{ "aes-256-xts", "aria-128-cbc", "camellia-256-cbc", "sm4-cbc",
        "des-ede3-cbc" }) |name| {
        var message_buffer: [96]u8 = undefined;
        const message = try std.fmt.bufPrint(
            &message_buffer,
            "{s} is not implemented in jsn yet",
            .{name},
        );
        try expect_error(
            rt,
            try outcome_of_method(rt, crypto, "createCipheriv", &.{ text(rt, name), key, iv }),
            "Error",
            "ERR_NOT_IMPLEMENTED",
            message,
        );
        try expect_error(
            rt,
            try outcome_of_method(rt, crypto, "createDecipheriv", &.{ text(rt, name), key, iv }),
            "Error",
            "ERR_NOT_IMPLEMENTED",
            message,
        );
    }
    try expect_error(
        rt,
        try outcome_of_method(rt, crypto, "createCipheriv", &.{ number(1), key, iv }),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        null,
    );
    try expect_error(
        rt,
        try outcome_of_method(
            rt,
            crypto,
            "createCipheriv",
            &.{ text(rt, "aes-256-cbc"), try buffer_alloc(&setup, 31, 7), iv },
        ),
        "RangeError",
        "ERR_CRYPTO_INVALID_KEYLEN",
        "Invalid key length",
    );
    try expect_error(
        rt,
        try outcome_of_method(
            rt,
            crypto,
            "createCipheriv",
            &.{ text(rt, "aes-256-cbc"), try buffer_alloc(&setup, 33, 7), iv },
        ),
        "RangeError",
        "ERR_CRYPTO_INVALID_KEYLEN",
        null,
    );
    try expect_error(
        rt,
        try outcome_of_method(rt, crypto, "createCipheriv", &.{ text(rt, "aes-256-cbc"), number(1),
            iv }),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        null,
    );
    const iv_cases = [_]struct { []const u8, Value }{
        .{ "aes-256-cbc", try buffer_alloc(&setup, 15, 3) },
        .{ "aes-256-cbc", null_value },
        .{ "aes-256-gcm", try buffer_alloc(&setup, 0, 3) },
        .{ "aes-256-ccm", try buffer_alloc(&setup, 6, 3) },
        .{ "aes-256-ccm", try buffer_alloc(&setup, 14, 3) },
        .{ "chacha20-poly1305", iv },
    };
    for (iv_cases) |case| {
        try expect_error(
            rt,
            try outcome_of_method(
                rt,
                crypto,
                "createCipheriv",
                &.{ text(rt, case[0]), key, case[1] },
            ),
            "TypeError",
            "ERR_CRYPTO_INVALID_IV",
            "Invalid initialization vector",
        );
    }
    try expect_error(
        rt,
        try outcome_of_method(
            rt,
            crypto,
            "createCipheriv",
            &.{ text(rt, "aes-128-ecb"), try buffer_alloc(&setup, 16, 7), iv },
        ),
        "TypeError",
        "ERR_CRYPTO_INVALID_IV",
        null,
    );
    try expect_error(
        rt,
        try outcome_of_method(
            rt,
            crypto,
            "createCipheriv",
            &.{ text(rt, "aes-256-cbc"), key, number(1) },
        ),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        null,
    );
    const tag_option_cases = [_]Value{ number(3), number(-1), number(17), number(4.5) };
    for (tag_option_cases) |given| {
        try expect_error(
            rt,
            try outcome_of_method(
                rt,
                crypto,
                "createCipheriv",
                &.{ text(rt, "aes-256-gcm"), key, iv12, object_of(rt, &.{.{ "authTagLength",
                    given }}) },
            ),
            "TypeError",
            "ERR_CRYPTO_INVALID_AUTH_TAG",
            null,
        );
    }
    try expect_error(
        rt,
        try outcome_of_method(
            rt,
            crypto,
            "createCipheriv",
            &.{ text(rt, "aes-256-gcm"), key, iv12, object_of(rt, &.{.{ "authTagLength", text(rt,
                "x") }}) },
        ),
        "TypeError",
        "ERR_INVALID_ARG_VALUE",
        null,
    );
    try expect_error(
        rt,
        try outcome_of_method(
            rt,
            crypto,
            "createCipheriv",
            &.{ text(rt, "aes-256-cbc"), key, iv, object_of(rt, &.{.{ "authTagLength",
                number(16) }}) },
        ),
        "TypeError",
        "ERR_CRYPTO_INVALID_AUTH_TAG",
        null,
    );
}

//
// Checks randomBytes, randomFill, randomFillSync and randomInt: the
// lengths and ranges they give, the callback forms and the validation
// errors node gives.
//
test "randomBytes, randomFill and randomInt" {
    var setup: Setup = undefined;
    try setup.init();
    defer setup.deinit();
    const rt = setup.rt;
    const crypto = setup.crypto;
    for ([_]f64{ 0, 1, 16, 1024 }) |size| {
        const made = try method(rt, crypto, "randomBytes", &.{number(size)});
        try expect_buffer_length(&setup, made, size);
    }
    const first = try method(rt, crypto, "randomBytes", &.{number(32)});
    const second = try method(rt, crypto, "randomBytes", &.{number(32)});
    const same = try method(rt, first, "equals", &.{second});
    try expect_bool(same, false);
    // The callback form returns undefined and calls back after the
    // current turn with a null error and the bytes.
    const recorder = make_recorder(rt);
    try testing.expectEqual(
        undefined_value,
        try method(rt, crypto, "randomBytes", &.{ number(8), recorder.callback }),
    );
    try expect_number(try property(rt, recorder.state, "count"), 0);
    try expect_buffer_length(&setup, try recorded_result(rt, &recorder), 8);
    try expect_error(
        rt,
        try outcome_of_method(rt, crypto, "randomBytes", &.{number(-1)}),
        "RangeError",
        "ERR_OUT_OF_RANGE",
        "The value of \"size\" is out of range. It must be >= 0 && <= 2147483647. Received -1",
    );
    try expect_error(
        rt,
        try outcome_of_method(rt, crypto, "randomBytes", &.{text(rt, "x")}),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        null,
    );
    try expect_error(
        rt,
        try outcome_of_method(rt, crypto, "randomBytes", &.{}),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        null,
    );
    try expect_error(
        rt,
        try outcome_of_method(rt, crypto, "randomBytes", &.{ number(1), text(rt, "x") }),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        null,
    );
    // randomFillSync fills the range named and returns the buffer,
    // leaving the bytes outside the range as they were.
    const filled = try buffer_alloc(&setup, 8, 0);
    try testing.expectEqual(
        filled,
        try method(rt, crypto, "randomFillSync", &.{ filled, number(2), number(4) }),
    );
    try expect_number(try object.get_property(rt, filled, object.index_key(0)), 0);
    try expect_number(try object.get_property(rt, filled, object.index_key(1)), 0);
    try expect_number(try object.get_property(rt, filled, object.index_key(6)), 0);
    try expect_number(try object.get_property(rt, filled, object.index_key(7)), 0);
    const view = try uint8_alloc(rt, 16, 0);
    try testing.expectEqual(view, try method(rt, crypto, "randomFillSync", &.{view}));
    const array_buffer = try array_buffer_of(rt, &[_]u8{0} ** 16);
    try testing.expectEqual(
        array_buffer,
        try method(rt, crypto, "randomFillSync", &.{array_buffer}),
    );
    try expect_error(
        rt,
        try outcome_of_method(rt, crypto, "randomFillSync", &.{text(rt, "x")}),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        null,
    );
    try expect_error(
        rt,
        try outcome_of_method(
            rt,
            crypto,
            "randomFillSync",
            &.{ try buffer_alloc(&setup, 4, 0), number(5) },
        ),
        "RangeError",
        "ERR_OUT_OF_RANGE",
        null,
    );
    try expect_error(
        rt,
        try outcome_of_method(
            rt,
            crypto,
            "randomFillSync",
            &.{ try buffer_alloc(&setup, 4, 0), number(3), number(2) },
        ),
        "RangeError",
        "ERR_OUT_OF_RANGE",
        "The value of \"size + offset\" is out of range. It must be <= 4. Received 5",
    );
    try expect_error(
        rt,
        try outcome_of_method(
            rt,
            crypto,
            "randomFillSync",
            &.{ try buffer_alloc(&setup, 4, 0), number(-1) },
        ),
        "RangeError",
        "ERR_OUT_OF_RANGE",
        null,
    );
    // randomFill takes the callback after the buffer, after the offset
    // or after the size, and calls back with the buffer.
    var fill_form: usize = 0;
    while (fill_form < 3) : (fill_form += 1) {
        const fill_recorder = make_recorder(rt);
        const target = try buffer_alloc(&setup, 8, 0);
        var arguments: [4]Value = undefined;
        arguments[0] = target;
        var count: usize = 1;
        if (fill_form >= 1) {
            arguments[count] = number(2);
            count += 1;
        }
        if (fill_form >= 2) {
            arguments[count] = number(4);
            count += 1;
        }
        arguments[count] = fill_recorder.callback;
        count += 1;
        try testing.expectEqual(
            undefined_value,
            try method(rt, crypto, "randomFill", arguments[0..count]),
        );
        const result = try recorded_result(rt, &fill_recorder);
        try testing.expectEqual(target, result);
    }
    try expect_error(
        rt,
        try outcome_of_method(rt, crypto, "randomFill", &.{try buffer_alloc(&setup, 8, 0)}),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        null,
    );
    try expect_error(
        rt,
        try outcome_of_method(
            rt,
            crypto,
            "randomFill",
            &.{ try buffer_alloc(&setup, 4, 0), number(3), number(2), recorder.callback },
        ),
        "RangeError",
        "ERR_OUT_OF_RANGE",
        null,
    );
    // randomInt gives a value in the range named, the only value of a
    // one-value range, and values in a negative range.
    var draws: u32 = 0;
    while (draws < 100) : (draws += 1) {
        const made = try method(rt, crypto, "randomInt", &.{ number(5), number(15) });
        const value = value_module.to_number_unchecked(made);
        try testing.expect(value >= 5 and value < 15);
        try testing.expectEqual(value, @floor(value));
        const single = try method(rt, crypto, "randomInt", &.{number(1)});
        try expect_number(single, 0);
    }
    try expect_number(
        try method(rt, crypto, "randomInt", &.{ number(-5), number(-4) }),
        -5,
    );
    const wide = try method(rt, crypto, "randomInt", &.{number(281474976710655)});
    const wide_value = value_module.to_number_unchecked(wide);
    try testing.expect(wide_value >= 0 and wide_value < 281474976710655);
    const int_recorder = make_recorder(rt);
    try testing.expectEqual(
        undefined_value,
        try method(rt, crypto, "randomInt", &.{ number(5), number(6), int_recorder.callback }),
    );
    try expect_number(try recorded_result(rt, &int_recorder), 5);
    const max_recorder = make_recorder(rt);
    _ = try method(rt, crypto, "randomInt", &.{ number(1), max_recorder.callback });
    try expect_number(try recorded_result(rt, &max_recorder), 0);
    try expect_error(
        rt,
        try outcome_of_method(rt, crypto, "randomInt", &.{ number(5), number(5) }),
        "RangeError",
        "ERR_OUT_OF_RANGE",
        "The value of \"max\" is out of range. It must be greater than " ++
            "the value of \"min\" (5). Received 5",
    );
    try expect_error(
        rt,
        try outcome_of_method(rt, crypto, "randomInt", &.{ number(6), number(5) }),
        "RangeError",
        "ERR_OUT_OF_RANGE",
        null,
    );
    try expect_error(
        rt,
        try outcome_of_method(rt, crypto, "randomInt", &.{number(0)}),
        "RangeError",
        "ERR_OUT_OF_RANGE",
        null,
    );
    try expect_error(
        rt,
        try outcome_of_method(rt, crypto, "randomInt", &.{text(rt, "x")}),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        null,
    );
    try expect_error(
        rt,
        try outcome_of_method(rt, crypto, "randomInt", &.{number(1.5)}),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        null,
    );
    try expect_error(
        rt,
        try outcome_of_method(rt, crypto, "randomInt", &.{number(281474976710656)}),
        "RangeError",
        "ERR_OUT_OF_RANGE",
        null,
    );
    try expect_error(
        rt,
        try outcome_of_method(rt, crypto, "randomInt", &.{ number(1), text(rt, "x") }),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        null,
    );
}

//
// Checks randomUUID and randomUUIDv7, getRandomValues on the module and
// on the webcrypto object, and timingSafeEqual.
//
test "randomUUID, getRandomValues and timingSafeEqual" {
    var setup: Setup = undefined;
    try setup.init();
    defer setup.deinit();
    const rt = setup.rt;
    const crypto = setup.crypto;
    try expect_uuid(rt, try method(rt, crypto, "randomUUID", &.{}), '4');
    try expect_uuid(
        rt,
        try method(
            rt,
            crypto,
            "randomUUID",
            &.{object_of(rt, &.{.{ "disableEntropyCache", value_module.true_value }})},
        ),
        '4',
    );
    try expect_uuid(
        rt,
        try method(
            rt,
            crypto,
            "randomUUID",
            &.{object_of(rt, &.{.{ "disableEntropyCache", value_module.false_value }})},
        ),
        '4',
    );
    const first_uuid = try method(rt, crypto, "randomUUID", &.{});
    const second_uuid = try method(rt, crypto, "randomUUID", &.{});
    try testing.expect(!string.equals(rt, first_uuid, second_uuid));
    try expect_error(
        rt,
        try outcome_of_method(
            rt,
            crypto,
            "randomUUID",
            &.{object_of(rt, &.{.{ "disableEntropyCache", text(rt, "x") }})},
        ),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        null,
    );
    // A version 7 UUID holds the current time in its first fields.
    const uuid_v7 = try method(rt, crypto, "randomUUIDv7", &.{});
    try expect_uuid(rt, uuid_v7, '7');
    const date_global = try node_shared.read_global(rt, "Date");
    const now = value_module.to_number_unchecked(try method(rt, date_global, "now", &.{}));
    const words = string.units_of(rt, uuid_v7).latin1.?;
    var stamp: u64 = 0;
    for (words[0..8]) |character| {
        stamp = stamp * 16 + try std.fmt.charToDigit(character, 16);
    }
    for (words[9..13]) |character| {
        stamp = stamp * 16 + try std.fmt.charToDigit(character, 16);
    }
    const stamp_number: f64 = @floatFromInt(stamp);
    try testing.expect(@abs(now - stamp_number) < 60000);
    try expect_error(
        rt,
        try outcome_of_method(
            rt,
            crypto,
            "randomUUIDv7",
            &.{object_of(rt, &.{.{ "disableEntropyCache", number(1) }})},
        ),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        null,
    );
    // The webcrypto object's methods check their this value. These run
    // before the module getRandomValues is read.
    const webcrypto = try property(rt, crypto, "webcrypto");
    try expect_uuid(rt, try method(rt, webcrypto, "randomUUID", &.{}), '4');
    const web_random = try property(rt, webcrypto, "getRandomValues");
    try expect_error(
        rt,
        outcome_of_call(rt, web_random, object.create_plain_object(rt), &.{try uint8_alloc(rt, 4,
            0)}),
        "TypeError",
        "ERR_INVALID_THIS",
        null,
    );
    const web_uuid = try property(rt, webcrypto, "randomUUID");
    try expect_error(
        rt,
        outcome_of_call(rt, web_uuid, object.create_plain_object(rt), &.{}),
        "TypeError",
        "ERR_INVALID_THIS",
        null,
    );
    // getRandomValues fills an integer TypedArray and returns it, on the
    // module and on the webcrypto object.
    const module_random = try property(rt, crypto, "getRandomValues");
    const view = try uint8_alloc(rt, 32, 0);
    try testing.expectEqual(
        view,
        try function.call(rt, module_random, undefined_value, &.{view}),
    );
    const wide_view = try method(rt, webcrypto, "getRandomValues", &.{
        try function.construct(
            rt,
            try node_shared.read_global(rt, "Uint32Array"),
            &.{number(4)},
            try node_shared.read_global(rt, "Uint32Array"),
        ),
    });
    try expect_number(try property(rt, wide_view, "length"), 4);
    for ([_][]const u8{
        "Int8Array", "Uint8ClampedArray", "Int16Array", "Uint16Array",
        "Int32Array", "Uint32Array",
    }) |name| {
        const constructor = try node_shared.read_global(rt, name);
        const made = try function.construct(rt, constructor, &.{number(8)}, constructor);
        try testing.expectEqual(
            made,
            try function.call(rt, module_random, undefined_value, &.{made}),
        );
    }
    const largest = try uint8_alloc(rt, 65536, 0);
    try testing.expectEqual(
        largest,
        try function.call(rt, module_random, undefined_value, &.{largest}),
    );
    try expect_error(
        rt,
        outcome_of_call(rt, module_random, undefined_value, &.{try uint8_alloc(rt, 65537, 0)}),
        "QuotaExceededError",
        null,
        "The requested length exceeds 65,536 bytes",
    );
    for ([_][]const u8{ "Float32Array", "Float64Array" }) |name| {
        const constructor = try node_shared.read_global(rt, name);
        const made = try function.construct(rt, constructor, &.{number(2)}, constructor);
        try expect_error(
            rt,
            outcome_of_call(rt, module_random, undefined_value, &.{made}),
            "TypeMismatchError",
            null,
            "The data argument must be an integer-type TypedArray",
        );
    }
    const data_view_global = try node_shared.read_global(rt, "DataView");
    const data_view = try function.construct(
        rt,
        data_view_global,
        &.{try array_buffer_of(rt, "12345678")},
        data_view_global,
    );
    try expect_error(
        rt,
        outcome_of_call(rt, module_random, undefined_value, &.{data_view}),
        "TypeMismatchError",
        null,
        null,
    );
    for ([_]Value{
        text(rt, "x"),
        number(1),
        object.create_plain_object(rt),
        try array_buffer_of(rt, "1234"),
    }) |bad| {
        try expect_error(
            rt,
            outcome_of_call(rt, module_random, undefined_value, &.{bad}),
            "TypeError",
            "ERR_INVALID_ARG_TYPE",
            null,
        );
    }
    // timingSafeEqual compares bytes of the same length in each byte
    // form, and throws for different lengths and wrong types.
    try expect_bool(
        try method(
            rt,
            crypto,
            "timingSafeEqual",
            &.{ try buffer_text(&setup, "ab"), try buffer_text(&setup, "ab") },
        ),
        true,
    );
    try expect_bool(
        try method(
            rt,
            crypto,
            "timingSafeEqual",
            &.{ try buffer_text(&setup, "ab"), try buffer_text(&setup, "ac") },
        ),
        false,
    );
    try expect_bool(
        try method(
            rt,
            crypto,
            "timingSafeEqual",
            &.{ try buffer_alloc(&setup, 0, 0), try uint8_alloc(rt, 0, 0) },
        ),
        true,
    );
    try expect_bool(
        try method(
            rt,
            crypto,
            "timingSafeEqual",
            &.{ try array_buffer_of(rt, "ab"), try uint8_of(rt, "ab") },
        ),
        true,
    );
    const timing_view = try function.construct(
        rt,
        data_view_global,
        &.{try array_buffer_of(rt, "ab")},
        data_view_global,
    );
    try expect_bool(
        try method(
            rt,
            crypto,
            "timingSafeEqual",
            &.{ timing_view, try buffer_text(&setup, "ab") },
        ),
        true,
    );
    try expect_error(
        rt,
        try outcome_of_method(
            rt,
            crypto,
            "timingSafeEqual",
            &.{ try buffer_text(&setup, "a"), try buffer_text(&setup, "ab") },
        ),
        "RangeError",
        "ERR_CRYPTO_TIMING_SAFE_EQUAL_LENGTH",
        "Input buffers must have the same byte length",
    );
    try expect_error(
        rt,
        try outcome_of_method(
            rt,
            crypto,
            "timingSafeEqual",
            &.{ text(rt, "a"), try buffer_text(&setup, "a") },
        ),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        "The \"buf1\" argument must be an instance of ArrayBuffer, Buffer, " ++
            "TypedArray, or DataView.",
    );
    try expect_error(
        rt,
        try outcome_of_method(
            rt,
            crypto,
            "timingSafeEqual",
            &.{ try buffer_text(&setup, "a"), number(1) },
        ),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        null,
    );
}

//
// Checks pbkdf2Sync and pbkdf2 against known values for several
// digests, the password and salt forms, the callback form including an
// error delivered to the callback, and the validation errors.
//
test "pbkdf2 derives the known keys" {
    var setup: Setup = undefined;
    try setup.init();
    defer setup.deinit();
    const rt = setup.rt;
    const crypto = setup.crypto;
    // Each case is the digest, the iteration count, the key length and
    // the key derived from "password" and "salt", in hexadecimal.
    const cases = [_]struct { []const u8, f64, f64, []const u8 }{
        .{ "sha1", 1000, 32, "6e88be8bad7eae9d9e10aa061224034fed48d03fcbad968b56006784539d5214" },
        .{ "sha256", 1000, 32, "632c2812e46d4604102ba7618e9d6d7d2f8128f6266b4a03264d2a0460b7dcb3" },
        .{ "sha512", 1000, 32, "afe6c5530785b6cc6b1c6453384731bd5ee432ee549fd42fb6695779ad8a1c5b" },
        .{ "md5", 10, 16, "d77d26f3ce166f9dc607a5de3a00718c" },
        .{ "sha-256", 1000, 16, "632c2812e46d4604102ba7618e9d6d7d" },
    };
    for (cases) |case| {
        const made = try method(
            rt,
            crypto,
            "pbkdf2Sync",
            &.{
                text(rt, "password"),
                text(rt, "salt"),
                number(case[1]),
                number(case[2]),
                text(rt, case[0]),
            },
        );
        try expect_buffer_length(&setup, made, case[2]);
        try expect_hex(&setup, made, case[3]);
    }
    const buffered = try method(
        rt,
        crypto,
        "pbkdf2Sync",
        &.{
            try buffer_text(&setup, "password"),
            try uint8_of(rt, "salt"),
            number(1000),
            number(32),
            text(rt, "sha256"),
        },
    );
    try expect_hex(
        &setup,
        buffered,
        "632c2812e46d4604102ba7618e9d6d7d2f8128f6266b4a03264d2a0460b7dcb3",
    );
    const recorder = make_recorder(rt);
    try testing.expectEqual(
        undefined_value,
        try method(
            rt,
            crypto,
            "pbkdf2",
            &.{
                text(rt, "password"),
                text(rt, "salt"),
                number(1000),
                number(16),
                text(rt, "sha256"),
                recorder.callback,
            },
        ),
    );
    try expect_hex(
        &setup,
        try recorded_result(rt, &recorder),
        "632c2812e46d4604102ba7618e9d6d7d",
    );
    // A zero key length fails in the derivation, so the callback form
    // delivers the error to the callback.
    const error_recorder = make_recorder(rt);
    _ = try method(
        rt,
        crypto,
        "pbkdf2",
        &.{
            text(rt, "password"),
            text(rt, "salt"),
            number(1000),
            number(0),
            text(rt, "sha256"),
            error_recorder.callback,
        },
    );
    try drain(rt);
    try expect_number(try property(rt, error_recorder.state, "count"), 1);
    const delivered = try property(rt, error_recorder.state, "error");
    try expect_text(rt, try property(rt, delivered, "name"), "Error");
    try expect_text(rt, try property(rt, delivered, "message"), "PBKDF2 derivation failed");
    try expect_error(
        rt,
        try outcome_of_method(
            rt,
            crypto,
            "pbkdf2Sync",
            &.{ text(rt, "password"), text(rt, "salt"), number(1000), number(0), text(rt,
                "sha256") },
        ),
        "Error",
        "",
        "PBKDF2 derivation failed",
    );
    try expect_error(
        rt,
        try outcome_of_method(
            rt,
            crypto,
            "pbkdf2Sync",
            &.{ text(rt, "password"), text(rt, "salt"), number(0), number(16), text(rt, "sha256") },
        ),
        "RangeError",
        "ERR_OUT_OF_RANGE",
        null,
    );
    try expect_error(
        rt,
        try outcome_of_method(
            rt,
            crypto,
            "pbkdf2Sync",
            &.{ text(rt, "password"), text(rt, "salt"), text(rt, "x"), number(16), text(rt,
                "sha256") },
        ),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        null,
    );
    try expect_error(
        rt,
        try outcome_of_method(
            rt,
            crypto,
            "pbkdf2Sync",
            &.{ text(rt, "password"), text(rt, "salt"), number(1), number(-1), text(rt, "sha256") },
        ),
        "RangeError",
        "ERR_OUT_OF_RANGE",
        null,
    );
    try expect_error(
        rt,
        try outcome_of_method(
            rt,
            crypto,
            "pbkdf2Sync",
            &.{ text(rt, "password"), text(rt, "salt"), number(1), number(16), text(rt, "bogus") },
        ),
        "TypeError",
        "ERR_CRYPTO_INVALID_DIGEST",
        "Invalid digest: bogus",
    );
    try expect_error(
        rt,
        try outcome_of_method(
            rt,
            crypto,
            "pbkdf2Sync",
            &.{ text(rt, "password"), text(rt, "salt"), number(1), number(16), text(rt,
                "shake128") },
        ),
        "TypeError",
        "ERR_CRYPTO_INVALID_DIGEST",
        null,
    );
    try expect_error(
        rt,
        try outcome_of_method(
            rt,
            crypto,
            "pbkdf2Sync",
            &.{ number(1), text(rt, "salt"), number(1), number(16), text(rt, "sha256") },
        ),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        null,
    );
    try expect_error(
        rt,
        try outcome_of_method(
            rt,
            crypto,
            "pbkdf2",
            &.{ text(rt, "password"), text(rt, "salt"), number(1), number(16), text(rt, "sha256") },
        ),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        null,
    );
    // Validation throws before the callback is queued, as node's does.
    const sync_recorder = make_recorder(rt);
    try expect_error(
        rt,
        try outcome_of_method(
            rt,
            crypto,
            "pbkdf2",
            &.{
                text(rt, "password"),
                text(rt, "salt"),
                number(1),
                number(16),
                text(rt, "bogus"),
                sync_recorder.callback,
            },
        ),
        "TypeError",
        "ERR_CRYPTO_INVALID_DIGEST",
        null,
    );
    try drain(rt);
    try expect_number(try property(rt, sync_recorder.state, "count"), 0);
}

//
// Checks scryptSync, scrypt, hkdfSync and hkdf against known values,
// their options and callback forms, and their validation errors.
//
test "scrypt and hkdf derive the known keys" {
    var setup: Setup = undefined;
    try setup.init();
    defer setup.deinit();
    const rt = setup.rt;
    const crypto = setup.crypto;
    const scrypt_default = try method(
        rt,
        crypto,
        "scryptSync",
        &.{ text(rt, "password"), text(rt, "salt"), number(32) },
    );
    try expect_hex(
        &setup,
        scrypt_default,
        "745731af4484f323968969eda289aeee005b5903ac561e64a5aca121797bf773",
    );
    const scrypt_small = try method(
        rt,
        crypto,
        "scryptSync",
        &.{
            text(rt, "password"),
            text(rt, "salt"),
            number(32),
            object_of(rt, &.{
                .{ "N", number(1024) },
                .{ "r", number(8) },
                .{ "p", number(1) },
            }),
        },
    );
    try expect_hex(
        &setup,
        scrypt_small,
        "16dbc8906763c7f048977a68f9d305f7710e068ca2cd95dab372125bb3f19608",
    );
    const scrypt_alias = try method(
        rt,
        crypto,
        "scryptSync",
        &.{
            try buffer_text(&setup, "password"),
            try buffer_text(&setup, "salt"),
            number(16),
            object_of(rt, &.{
                .{ "cost", number(1024) },
                .{ "blockSize", number(8) },
                .{ "parallelization", number(2) },
                .{ "maxmem", number(64 * 1024 * 1024) },
            }),
        },
    );
    try expect_hex(&setup, scrypt_alias, "1765486cf4c5597fb5308d16b99794d7");
    const recorder = make_recorder(rt);
    try testing.expectEqual(
        undefined_value,
        try method(
            rt,
            crypto,
            "scrypt",
            &.{
                text(rt, "password"),
                text(rt, "salt"),
                number(32),
                object_of(rt, &.{.{ "N", number(1024) }}),
                recorder.callback,
            },
        ),
    );
    try expect_hex(
        &setup,
        try recorded_result(rt, &recorder),
        "16dbc8906763c7f048977a68f9d305f7710e068ca2cd95dab372125bb3f19608",
    );
    const bare_recorder = make_recorder(rt);
    _ = try method(
        rt,
        crypto,
        "scrypt",
        &.{ text(rt, "password"), text(rt, "salt"), number(32), bare_recorder.callback },
    );
    try expect_hex(
        &setup,
        try recorded_result(rt, &bare_recorder),
        "745731af4484f323968969eda289aeee005b5903ac561e64a5aca121797bf773",
    );
    try expect_error(
        rt,
        try outcome_of_method(
            rt,
            crypto,
            "scryptSync",
            &.{
                text(rt, "password"),
                text(rt, "salt"),
                number(16),
                object_of(rt, &.{.{ "N", number(3) }}),
            },
        ),
        "RangeError",
        "ERR_CRYPTO_INVALID_SCRYPT_PARAMS",
        "Invalid scrypt params",
    );
    try expect_error(
        rt,
        try outcome_of_method(
            rt,
            crypto,
            "scryptSync",
            &.{
                text(rt, "password"),
                text(rt, "salt"),
                number(16),
                object_of(rt, &.{.{ "N", number(1) }}),
            },
        ),
        "RangeError",
        "ERR_CRYPTO_INVALID_SCRYPT_PARAMS",
        null,
    );
    try expect_error(
        rt,
        try outcome_of_method(
            rt,
            crypto,
            "scryptSync",
            &.{
                text(rt, "password"),
                text(rt, "salt"),
                number(16),
                object_of(rt, &.{
                    .{ "N", number(16384) },
                    .{ "maxmem", number(1024) },
                }),
            },
        ),
        "RangeError",
        "ERR_CRYPTO_INVALID_SCRYPT_PARAMS",
        "Invalid scrypt params: error:030000AC:digital envelope " ++
            "routines::memory limit exceeded",
    );
    try expect_error(
        rt,
        try outcome_of_method(
            rt,
            crypto,
            "scryptSync",
            &.{
                text(rt, "password"),
                text(rt, "salt"),
                number(16),
                object_of(rt, &.{.{ "N", text(rt, "x") }}),
            },
        ),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        null,
    );
    try expect_error(
        rt,
        try outcome_of_method(
            rt,
            crypto,
            "scryptSync",
            &.{ text(rt, "password"), text(rt, "salt"), number(-1) },
        ),
        "RangeError",
        "ERR_OUT_OF_RANGE",
        null,
    );
    try expect_error(
        rt,
        try outcome_of_method(
            rt,
            crypto,
            "scrypt",
            &.{ text(rt, "password"), text(rt, "salt"), number(16) },
        ),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        null,
    );
    // hkdf gives an ArrayBuffer of the length named.
    const hkdf_cases = [_]struct { []const u8, []const u8, []const u8, []const u8, f64,
        []const u8 }{
        .{
            "sha256",
            "ikm",
            "salt",
            "info",
            32,
            "fe8f9615d2374c0d17f77d1aeaf408c2e75fe0466073d0def23c733e2f862dfd",
        },
        .{
            "sha512",
            "ikm",
            "salt",
            "info",
            32,
            "f8666bd3fdd88840c947614272dd065c71c541b0de03ff738644dffc3facec64",
        },
        .{ "sha1", "ikm", "", "", 20, "2e36147cc4cc203aeec11aa6a9bf903ccd35552d" },
    };
    const array_buffer_global = try node_shared.read_global(rt, "ArrayBuffer");
    for (hkdf_cases) |case| {
        const made = try method(
            rt,
            crypto,
            "hkdfSync",
            &.{
                text(rt, case[0]),
                text(rt, case[1]),
                text(rt, case[2]),
                text(rt, case[3]),
                number(case[4]),
            },
        );
        try testing.expect(try is_instance(rt, made, array_buffer_global));
        try expect_number(try property(rt, made, "byteLength"), case[4]);
        try expect_hex(&setup, made, case[5]);
    }
    const hkdf_recorder = make_recorder(rt);
    try testing.expectEqual(
        undefined_value,
        try method(
            rt,
            crypto,
            "hkdf",
            &.{
                text(rt, "sha256"),
                text(rt, "ikm"),
                text(rt, "salt"),
                text(rt, "info"),
                number(32),
                hkdf_recorder.callback,
            },
        ),
    );
    try expect_hex(
        &setup,
        try recorded_result(rt, &hkdf_recorder),
        "fe8f9615d2374c0d17f77d1aeaf408c2e75fe0466073d0def23c733e2f862dfd",
    );
    const hkdf_error = make_recorder(rt);
    _ = try method(
        rt,
        crypto,
        "hkdf",
        &.{
            text(rt, "sha256"),
            text(rt, "ikm"),
            text(rt, "salt"),
            text(rt, "info"),
            number(0),
            hkdf_error.callback,
        },
    );
    try drain(rt);
    const delivered = try property(rt, hkdf_error.state, "error");
    try expect_text(rt, try property(rt, delivered, "message"), "HKDF derivation failed");
    try expect_error(
        rt,
        try outcome_of_method(
            rt,
            crypto,
            "hkdfSync",
            &.{ text(rt, "sha256"), text(rt, "ikm"), text(rt, "salt"), text(rt, "info"),
                number(0) },
        ),
        "Error",
        "",
        "HKDF derivation failed",
    );
    try expect_error(
        rt,
        try outcome_of_method(
            rt,
            crypto,
            "hkdfSync",
            &.{
                text(rt, "sha256"),
                text(rt, "ikm"),
                text(rt, "salt"),
                text(rt, "info"),
                number(255 * 32 + 1),
            },
        ),
        "RangeError",
        "ERR_CRYPTO_INVALID_KEYLEN",
        "Invalid key length",
    );
    try expect_error(
        rt,
        try outcome_of_method(
            rt,
            crypto,
            "hkdfSync",
            &.{ text(rt, "bogus"), text(rt, "ikm"), text(rt, "salt"), text(rt, "info"),
                number(32) },
        ),
        "TypeError",
        "ERR_CRYPTO_INVALID_DIGEST",
        null,
    );
    try expect_error(
        rt,
        try outcome_of_method(
            rt,
            crypto,
            "hkdfSync",
            &.{ text(rt, "shake256"), text(rt, "ikm"), text(rt, "salt"), text(rt, "info"),
                number(32) },
        ),
        "TypeError",
        "ERR_CRYPTO_INVALID_DIGEST",
        null,
    );
    try expect_error(
        rt,
        try outcome_of_method(
            rt,
            crypto,
            "hkdfSync",
            &.{ text(rt, "sha256"), number(1), text(rt, "salt"), text(rt, "info"), number(32) },
        ),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        null,
    );
    try expect_error(
        rt,
        try outcome_of_method(
            rt,
            crypto,
            "hkdf",
            &.{ text(rt, "sha256"), text(rt, "ikm"), text(rt, "salt"), text(rt, "info"),
                number(32) },
        ),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        null,
    );
}

//
// Checks createSecretKey and the KeyObject it gives: type,
// symmetricKeySize, export in buffer and JWK forms, equals, conversion
// to and from a CryptoKey, and the validation errors.
//
test "secret KeyObjects hold their bytes" {
    var setup: Setup = undefined;
    try setup.init();
    defer setup.deinit();
    const rt = setup.rt;
    const crypto = setup.crypto;
    const key = try method(
        rt,
        crypto,
        "createSecretKey",
        &.{try buffer_text(&setup, "secretkey123456")},
    );
    const key_class = try property(rt, crypto, "KeyObject");
    try testing.expect(try is_instance(rt, key, key_class));
    try expect_text(rt, try property(rt, key, "type"), "secret");
    try expect_number(try property(rt, key, "symmetricKeySize"), 15);
    try expect_buffer_text(&setup, try method(rt, key, "export", &.{}), "secretkey123456");
    try expect_buffer_text(
        &setup,
        try method(rt, key, "export", &.{object_of(rt, &.{.{ "format", text(rt, "buffer") }})}),
        "secretkey123456",
    );
    const jwk = try method(
        rt,
        key,
        "export",
        &.{object_of(rt, &.{.{ "format", text(rt, "jwk") }})},
    );
    try expect_text_array(rt, try keys_of(rt, jwk), &.{ "kty", "k" });
    try expect_text(rt, try property(rt, jwk, "kty"), "oct");
    try expect_text(rt, try property(rt, jwk, "k"), "c2VjcmV0a2V5MTIzNDU2");
    const object_global = try node_shared.read_global(rt, "Object");
    const to_string = try property(rt, try property(rt, object_global, "prototype"), "toString");
    try expect_text(
        rt,
        try function.call(rt, to_string, key, &.{}),
        "[object KeyObject]",
    );
    // A string key takes an encoding; bytes may be a TypedArray or an
    // ArrayBuffer.
    const hex_key = try method(
        rt,
        crypto,
        "createSecretKey",
        &.{ text(rt, "68656c6c6f"), text(rt, "hex") },
    );
    try expect_buffer_text(&setup, try method(rt, hex_key, "export", &.{}), "hello");
    const base64_key = try method(
        rt,
        crypto,
        "createSecretKey",
        &.{ text(rt, "aGVsbG8="), text(rt, "base64") },
    );
    try expect_buffer_text(&setup, try method(rt, base64_key, "export", &.{}), "hello");
    const view_key = try method(rt, crypto, "createSecretKey", &.{try uint8_of(rt, "hello")});
    try expect_number(try property(rt, view_key, "symmetricKeySize"), 5);
    const buffer_key = try method(
        rt,
        crypto,
        "createSecretKey",
        &.{try array_buffer_of(rt, "hello")},
    );
    try expect_bool(try method(rt, view_key, "equals", &.{buffer_key}), true);
    try expect_bool(
        try method(
            rt,
            key,
            "equals",
            &.{try method(rt, crypto, "createSecretKey", &.{text(rt, "secretkey123456")})},
        ),
        true,
    );
    try expect_bool(
        try method(
            rt,
            key,
            "equals",
            &.{try method(rt, crypto, "createSecretKey", &.{text(rt, "other")})},
        ),
        false,
    );
    try expect_bool(
        try method(
            rt,
            key,
            "equals",
            &.{try method(rt, crypto, "createSecretKey", &.{text(rt, "secretkey123457")})},
        ),
        false,
    );
    // Exporting gives a copy: changing it leaves the key as it was.
    const exported = try method(rt, key, "export", &.{});
    _ = try method(rt, exported, "fill", &.{number(0)});
    try expect_buffer_text(&setup, try method(rt, key, "export", &.{}), "secretkey123456");
    // toCryptoKey gives a CryptoKey for the algorithm named, and
    // KeyObject.from converts one back.
    const hmac_key = try method(
        rt,
        crypto,
        "createSecretKey",
        &.{try buffer_text(&setup, "key")},
    );
    const crypto_key = try method(
        rt,
        hmac_key,
        "toCryptoKey",
        &.{
            object_of(rt, &.{
                .{ "name", text(rt, "HMAC") },
                .{ "hash", text(rt, "SHA-256") },
            }),
            value_module.true_value,
            text_array_of(rt, &.{ "sign", "verify" }),
        },
    );
    try expect_text(rt, try property(rt, crypto_key, "type"), "secret");
    const back = try method(rt, key_class, "from", &.{crypto_key});
    try expect_bool(try method(rt, back, "equals", &.{hmac_key}), true);
    try expect_error(
        rt,
        try outcome_of_method(rt, key_class, "from", &.{key}),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        null,
    );
    try expect_error(
        rt,
        try outcome_of_method(
            rt,
            hmac_key,
            "toCryptoKey",
            &.{ text(rt, "bogus"), value_module.true_value, text_array_of(rt, &.{"sign"}) },
        ),
        "NotSupportedError",
        null,
        "Unrecognized algorithm name",
    );
    // Validation: a key of the wrong type, an unknown encoding, a bad
    // export format, equals against a non-key and a direct KeyObject
    // construction.
    try expect_error(
        rt,
        try outcome_of_method(rt, crypto, "createSecretKey", &.{number(1)}),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        null,
    );
    try expect_error(
        rt,
        try outcome_of_method(
            rt,
            crypto,
            "createSecretKey",
            &.{ text(rt, "abc"), text(rt, "bogus") },
        ),
        "TypeError",
        "ERR_UNKNOWN_ENCODING",
        "Unknown encoding: bogus",
    );
    try expect_error(
        rt,
        try outcome_of_method(
            rt,
            key,
            "export",
            &.{object_of(rt, &.{.{ "format", text(rt, "pem") }})},
        ),
        "TypeError",
        "ERR_INVALID_ARG_VALUE",
        null,
    );
    try expect_error(
        rt,
        try outcome_of_method(rt, key, "equals", &.{try buffer_text(&setup, "secretkey123456")}),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        null,
    );
    try expect_error(
        rt,
        outcome_of_construct(rt, key_class, &.{}),
        "TypeError",
        "ERR_INVALID_ARG_VALUE",
        null,
    );
    const type_getter = blk: {
        var descriptor: object.PropertyDescriptor = .{};
        const prototype = try property(rt, key_class, "prototype");
        const found = try object.get_own_property(
            rt,
            prototype,
            define.key_of(rt, "type"),
            &descriptor,
        );
        try testing.expect(found);
        break :blk descriptor.getter;
    };
    try expect_error(
        rt,
        outcome_of_call(rt, type_getter, object.create_plain_object(rt), &.{}),
        "TypeError",
        "ERR_INVALID_THIS",
        null,
    );
}

//
// Checks generateKeySync and generateKey: the key sizes hmac and aes
// give, the callback form and the validation errors.
//
test "generateKey gives secret keys of the length named" {
    var setup: Setup = undefined;
    try setup.init();
    defer setup.deinit();
    const rt = setup.rt;
    const crypto = setup.crypto;
    const hmac_cases = [_]struct { f64, f64 }{
        .{ 8, 1 },
        .{ 128, 16 },
        .{ 255, 32 },
        .{ 256, 32 },
        .{ 512, 64 },
    };
    for (hmac_cases) |case| {
        const made = try method(
            rt,
            crypto,
            "generateKeySync",
            &.{ text(rt, "hmac"), object_of(rt, &.{.{ "length", number(case[0]) }}) },
        );
        try expect_text(rt, try property(rt, made, "type"), "secret");
        try expect_number(try property(rt, made, "symmetricKeySize"), case[1]);
    }
    for ([_]f64{ 128, 192, 256 }) |length| {
        const made = try method(
            rt,
            crypto,
            "generateKeySync",
            &.{ text(rt, "aes"), object_of(rt, &.{.{ "length", number(length) }}) },
        );
        try expect_number(try property(rt, made, "symmetricKeySize"), length / 8);
    }
    const recorder = make_recorder(rt);
    try testing.expectEqual(
        undefined_value,
        try method(
            rt,
            crypto,
            "generateKey",
            &.{
                text(rt, "aes"),
                object_of(rt, &.{.{ "length", number(256) }}),
                recorder.callback,
            },
        ),
    );
    const generated = try recorded_result(rt, &recorder);
    try expect_number(try property(rt, generated, "symmetricKeySize"), 32);
    // A generated AES key encrypts and decrypts.
    const cipher = try method(
        rt,
        crypto,
        "createCipheriv",
        &.{ text(rt, "aes-256-gcm"), generated, try buffer_alloc(&setup, 12, 1) },
    );
    const sealed = try method(rt, cipher, "update", &.{text(rt, "secret text")});
    _ = try method(rt, cipher, "final", &.{});
    const tag = try method(rt, cipher, "getAuthTag", &.{});
    const decipher = try method(
        rt,
        crypto,
        "createDecipheriv",
        &.{ text(rt, "aes-256-gcm"), generated, try buffer_alloc(&setup, 12, 1) },
    );
    _ = try method(rt, decipher, "setAuthTag", &.{tag});
    try expect_buffer_text(
        &setup,
        try method(rt, decipher, "update", &.{sealed}),
        "secret text",
    );
    _ = try method(rt, decipher, "final", &.{});
    try expect_error(
        rt,
        try outcome_of_method(
            rt,
            crypto,
            "generateKeySync",
            &.{ text(rt, "bogus"), object_of(rt, &.{.{ "length", number(128) }}) },
        ),
        "TypeError",
        "ERR_INVALID_ARG_VALUE",
        null,
    );
    try expect_error(
        rt,
        try outcome_of_method(
            rt,
            crypto,
            "generateKeySync",
            &.{ number(1), object_of(rt, &.{.{ "length", number(128) }}) },
        ),
        "TypeError",
        "ERR_INVALID_ARG_VALUE",
        null,
    );
    try expect_error(
        rt,
        try outcome_of_method(
            rt,
            crypto,
            "generateKeySync",
            &.{ text(rt, "aes"), object_of(rt, &.{.{ "length", number(129) }}) },
        ),
        "TypeError",
        "ERR_INVALID_ARG_VALUE",
        "The property 'options.length' must be one of: 128, 192, 256. Received 129",
    );
    try expect_error(
        rt,
        try outcome_of_method(rt, crypto, "generateKeySync", &.{text(rt, "aes")}),
        "TypeError",
        "ERR_INVALID_ARG_VALUE",
        null,
    );
    try expect_error(
        rt,
        try outcome_of_method(
            rt,
            crypto,
            "generateKeySync",
            &.{ text(rt, "hmac"), object_of(rt, &.{.{ "length", number(7) }}) },
        ),
        "RangeError",
        "ERR_OUT_OF_RANGE",
        null,
    );
    try expect_error(
        rt,
        try outcome_of_method(
            rt,
            crypto,
            "generateKeySync",
            &.{ text(rt, "hmac"), object_of(rt, &.{.{ "length", text(rt, "x") }}) },
        ),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        null,
    );
    try expect_error(
        rt,
        try outcome_of_method(
            rt,
            crypto,
            "generateKey",
            &.{ text(rt, "aes"), object_of(rt, &.{.{ "length", number(128) }}) },
        ),
        "TypeError",
        "ERR_INVALID_ARG_TYPE",
        null,
    );
}

//
// Returns the SubtleCrypto instance the module gives.
//
fn subtle_of(setup: *Setup) !Value {
    return property(setup.rt, setup.crypto, "subtle");
}

//
// Imports raw key bytes for an algorithm object through
// subtle.importKey and waits for the CryptoKey.
//
fn import_key(
    setup: *Setup,
    bytes: Value,
    algorithm: Value,
    extractable: bool,
    usages: []const []const u8,
) !Value {
    const subtle = try subtle_of(setup);
    const promise_value = try method(
        setup.rt,
        subtle,
        "importKey",
        &.{
            text(setup.rt, "raw"),
            bytes,
            algorithm,
            if (extractable) value_module.true_value else value_module.false_value,
            text_array_of(setup.rt, usages),
        },
    );
    return await_value(setup.rt, promise_value);
}

//
// Imports the bytes "key" as an HMAC CryptoKey for the hash named, with
// sign and verify usages.
//
fn import_hmac_key(setup: *Setup, hash: []const u8) !Value {
    const algorithm = object_of(setup.rt, &.{
        .{ "name", text(setup.rt, "HMAC") },
        .{ "hash", text(setup.rt, hash) },
    });
    return import_key(
        setup,
        try uint8_of(setup.rt, "key"),
        algorithm,
        true,
        &.{ "sign", "verify" },
    );
}

//
// Imports a key of 7 bytes of the length named as an AES CryptoKey for
// the algorithm named, with encrypt and decrypt usages.
//
fn import_aes_key(setup: *Setup, name: []const u8, length: f64) !Value {
    return import_key(
        setup,
        try uint8_alloc(setup.rt, length, 7),
        object_of(setup.rt, &.{.{ "name", text(setup.rt, name) }}),
        true,
        &.{ "encrypt", "decrypt" },
    );
}

//
// Checks subtle.digest for the four hashes, subtle.sign and
// subtle.verify for HMAC under each hash, and their rejections.
//
test "subtle digest, sign and verify" {
    var setup: Setup = undefined;
    try setup.init();
    defer setup.deinit();
    const rt = setup.rt;
    const subtle = try subtle_of(&setup);
    const digest_cases = [_]struct { []const u8, []const u8 }{
        .{ "SHA-1", "a9993e364706816aba3e25717850c26c9cd0d89d" },
        .{ "SHA-256", "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad" },
        .{
            "SHA-384",
            "cb00753f45a35e8bb5a03d699ac65007272c32ab0eded1631a8b" ++
                "605a43ff5bed8086072ba1e7cc2358baeca134c825a7",
        },
        .{
            "SHA-512",
            "ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9e" ++
                "eee64b55d39a2192992a274fc1a836ba3c23a3feebbd454d4423" ++
                "643ce80e2a9ac94fa54ca49f",
        },
    };
    const array_buffer_global = try node_shared.read_global(rt, "ArrayBuffer");
    const promise_global = try node_shared.read_global(rt, "Promise");
    for (digest_cases) |case| {
        const promise_value = try method(
            rt,
            subtle,
            "digest",
            &.{ text(rt, case[0]), try uint8_of(rt, "abc") },
        );
        try testing.expect(try is_instance(rt, promise_value, promise_global));
        const made = try await_value(rt, promise_value);
        try testing.expect(try is_instance(rt, made, array_buffer_global));
        try expect_hex(&setup, made, case[1]);
    }
    // The algorithm may be an object, in any case, and the data may be a
    // Buffer, a DataView or an ArrayBuffer.
    const object_digest = try await_value(
        rt,
        try method(
            rt,
            subtle,
            "digest",
            &.{
                object_of(rt, &.{.{ "name", text(rt, "sha-256") }}),
                try buffer_text(&setup, "abc"),
            },
        ),
    );
    try expect_hex(
        &setup,
        object_digest,
        "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
    );
    const buffer_digest = try await_value(
        rt,
        try method(rt, subtle, "digest", &.{ text(rt, "SHA-256"), try array_buffer_of(rt, "abc") }),
    );
    try expect_hex(
        &setup,
        buffer_digest,
        "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
    );
    for ([_][]const u8{ "MD5", "SHA-224", "HMAC", "bogus" }) |name| {
        try expect_rejected(
            rt,
            try method(rt, subtle, "digest", &.{ text(rt, name), try uint8_of(rt, "abc") }),
            "NotSupportedError",
            "Unrecognized algorithm name",
        );
    }
    try expect_rejected(
        rt,
        try method(rt, subtle, "digest", &.{ text(rt, "SHA-256"), text(rt, "abc") }),
        "TypeError",
        "Failed to execute 'digest' on 'SubtleCrypto': 2nd argument is not " ++
            "instance of ArrayBuffer, Buffer, TypedArray, or DataView.",
    );
    // A subtle method called on another this value throws at once.
    const digest_method = try property(
        rt,
        try property(
            rt,
            try node_shared.read_global(rt, "SubtleCrypto"),
            "prototype",
        ),
        "digest",
    );
    try expect_error(
        rt,
        outcome_of_call(
            rt,
            digest_method,
            object.create_plain_object(rt),
            &.{ text(rt, "SHA-256"), try uint8_of(rt, "abc") },
        ),
        "TypeError",
        "ERR_INVALID_THIS",
        null,
    );
    // Sign and verify under each hash, with the known signatures of
    // "message" under the key "key".
    const sign_cases = [_]struct { []const u8, []const u8 }{
        .{ "SHA-1", "2088df74d5f2146b48146caf4965377e9d0be3a4" },
        .{ "SHA-256", "6e9ef29b75fffc5b7abae527d58fdadb2fe42e7219011976917343065f58ed4a" },
        .{
            "SHA-384",
            "0fd3ae3237be98c64a075b7394989fc6789f31788fada42eada8" ++
                "5ee6698bde2feae20b66271b67544b9062c773b2d86f",
        },
        .{
            "SHA-512",
            "e477384d7ca229dd1426e64b63ebf2d36ebd6d7e669a6735424e" ++
                "72ea6c01d3f8b56eb39c36d8232f5427999b8d1a3f9cd1128fc6" ++
                "9f4d75b434216810fa367e98",
        },
    };
    for (sign_cases) |case| {
        const key = try import_hmac_key(&setup, case[0]);
        try expect_text(rt, try property(rt, key, "type"), "secret");
        try expect_bool(try property(rt, key, "extractable"), true);
        const algorithm = try property(rt, key, "algorithm");
        try expect_text(rt, try property(rt, algorithm, "name"), "HMAC");
        try expect_number(try property(rt, algorithm, "length"), 24);
        try expect_text(
            rt,
            try property(rt, try property(rt, algorithm, "hash"), "name"),
            case[0],
        );
        try expect_text_array(
            rt,
            try property(rt, key, "usages"),
            &.{ "sign", "verify" },
        );
        const signature = try await_value(
            rt,
            try method(
                rt,
                subtle,
                "sign",
                &.{ text(rt, "HMAC"), key, try uint8_of(rt, "message") },
            ),
        );
        try expect_hex(&setup, signature, case[1]);
        try expect_bool(
            try await_value(
                rt,
                try method(
                    rt,
                    subtle,
                    "verify",
                    &.{ text(rt, "HMAC"), key, signature, try uint8_of(rt, "message") },
                ),
            ),
            true,
        );
        try expect_bool(
            try await_value(
                rt,
                try method(
                    rt,
                    subtle,
                    "verify",
                    &.{ text(rt, "HMAC"), key, signature, try uint8_of(rt, "other") },
                ),
            ),
            false,
        );
        try expect_bool(
            try await_value(
                rt,
                try method(
                    rt,
                    subtle,
                    "verify",
                    &.{ text(rt, "HMAC"), key, try uint8_of(rt, "short"), try uint8_of(rt,
                        "message") },
                ),
            ),
            false,
        );
    }
    // The usages array is a copy on every read.
    const key = try import_hmac_key(&setup, "SHA-256");
    const usages = try property(rt, key, "usages");
    _ = try method(rt, usages, "push", &.{text(rt, "encrypt")});
    try expect_text_array(rt, try property(rt, key, "usages"), &.{ "sign", "verify" });
    // A key without the usage, a key for another algorithm, a value that
    // is not a CryptoKey and another algorithm name all reject.
    const sign_only = try import_key(
        &setup,
        try uint8_of(rt, "key"),
        object_of(rt, &.{
            .{ "name", text(rt, "HMAC") },
            .{ "hash", text(rt, "SHA-256") },
        }),
        true,
        &.{"sign"},
    );
    try expect_rejected(
        rt,
        try method(
            rt,
            subtle,
            "verify",
            &.{ text(rt, "HMAC"), sign_only, try uint8_of(rt, "x"), try uint8_of(rt, "message") },
        ),
        "InvalidAccessError",
        "Key algorithm mismatch",
    );
    const aes_key = try import_aes_key(&setup, "AES-GCM", 32);
    try expect_rejected(
        rt,
        try method(rt, subtle, "sign", &.{ text(rt, "HMAC"), aes_key, try uint8_of(rt,
            "message") }),
        "InvalidAccessError",
        null,
    );
    try expect_rejected(
        rt,
        try method(
            rt,
            subtle,
            "sign",
            &.{ text(rt, "HMAC"), object.create_plain_object(rt), try uint8_of(rt, "message") },
        ),
        "InvalidAccessError",
        null,
    );
    try expect_rejected(
        rt,
        try method(rt, subtle, "sign", &.{ text(rt, "AES-GCM"), key, try uint8_of(rt, "message") }),
        "NotSupportedError",
        null,
    );
    try expect_rejected(
        rt,
        try method(rt, subtle, "sign", &.{ text(rt, "HMAC"), key, text(rt, "message") }),
        "TypeError",
        null,
    );
}

//
// Checks subtle.importKey, subtle.exportKey and subtle.generateKey for
// HMAC and the AES forms, in raw and JWK forms, and their rejections.
//
test "subtle importKey, exportKey and generateKey" {
    var setup: Setup = undefined;
    try setup.init();
    defer setup.deinit();
    const rt = setup.rt;
    const subtle = try subtle_of(&setup);
    // Exporting an HMAC key gives its bytes raw and its JWK with node's
    // fields in node's order.
    const hmac_key = try import_hmac_key(&setup, "SHA-256");
    const raw = try await_value(
        rt,
        try method(rt, subtle, "exportKey", &.{ text(rt, "raw"), hmac_key }),
    );
    try expect_hex(&setup, raw, "6b6579");
    const jwk = try await_value(
        rt,
        try method(rt, subtle, "exportKey", &.{ text(rt, "jwk"), hmac_key }),
    );
    try expect_text_array(
        rt,
        try keys_of(rt, jwk),
        &.{ "key_ops", "ext", "alg", "kty", "k" },
    );
    try expect_text_array(rt, try property(rt, jwk, "key_ops"), &.{ "sign", "verify" });
    try expect_bool(try property(rt, jwk, "ext"), true);
    try expect_text(rt, try property(rt, jwk, "alg"), "HS256");
    try expect_text(rt, try property(rt, jwk, "kty"), "oct");
    try expect_text(rt, try property(rt, jwk, "k"), "a2V5");
    // Importing the JWK gives a key that signs the same.
    const imported = try await_value(
        rt,
        try method(
            rt,
            subtle,
            "importKey",
            &.{
                text(rt, "jwk"),
                jwk,
                object_of(rt, &.{
                    .{ "name", text(rt, "HMAC") },
                    .{ "hash", text(rt, "SHA-256") },
                }),
                value_module.true_value,
                text_array_of(rt, &.{ "sign", "verify" }),
            },
        ),
    );
    const signature = try await_value(
        rt,
        try method(rt, subtle, "sign", &.{ text(rt, "HMAC"), imported, try uint8_of(rt,
            "message") }),
    );
    try expect_hex(
        &setup,
        signature,
        "6e9ef29b75fffc5b7abae527d58fdadb2fe42e7219011976917343065f58ed4a",
    );
    // The JWK alg name follows the algorithm and key length.
    const alg_cases = [_]struct { []const u8, f64, []const u8, []const u8 }{
        .{ "AES-GCM", 16, "A128GCM", "encrypt" },
        .{ "AES-GCM", 24, "A192GCM", "encrypt" },
        .{ "AES-GCM", 32, "A256GCM", "encrypt" },
        .{ "AES-CTR", 32, "A256CTR", "encrypt" },
        .{ "AES-CBC", 16, "A128CBC", "encrypt" },
        .{ "AES-KW", 32, "A256KW", "wrapKey" },
    };
    for (alg_cases) |case| {
        const usages: []const []const u8 = if (std.mem.eql(u8, case[3], "wrapKey"))
            &.{ "wrapKey", "unwrapKey" }
        else
            &.{ "encrypt", "decrypt" };
        const made = try import_key(
            &setup,
            try uint8_alloc(rt, case[1], 7),
            object_of(rt, &.{.{ "name", text(rt, case[0]) }}),
            true,
            usages,
        );
        const algorithm = try property(rt, made, "algorithm");
        try expect_text(rt, try property(rt, algorithm, "name"), case[0]);
        try expect_number(try property(rt, algorithm, "length"), case[1] * 8);
        const exported = try await_value(
            rt,
            try method(rt, subtle, "exportKey", &.{ text(rt, "jwk"), made }),
        );
        try expect_text(rt, try property(rt, exported, "alg"), case[2]);
        try expect_text(rt, try property(rt, exported, "kty"), "oct");
    }
    // A PBKDF2 key is never extractable, whatever importKey was given.
    const password = try import_key(
        &setup,
        try uint8_of(rt, "password"),
        text(rt, "PBKDF2"),
        true,
        &.{"deriveBits"},
    );
    try expect_bool(try property(rt, password, "extractable"), false);
    try expect_text(
        rt,
        try property(rt, try property(rt, password, "algorithm"), "name"),
        "PBKDF2",
    );
    try testing.expectEqual(
        undefined_value,
        try property(rt, try property(rt, password, "algorithm"), "length"),
    );
    // generateKey gives an HMAC key of the hash block length by default,
    // or the length named, and AES keys of 128, 192 or 256 bits.
    const generated_hmac = try await_value(
        rt,
        try method(
            rt,
            subtle,
            "generateKey",
            &.{
                object_of(rt, &.{
                    .{ "name", text(rt, "HMAC") },
                    .{ "hash", text(rt, "SHA-256") },
                }),
                value_module.true_value,
                text_array_of(rt, &.{ "sign", "verify" }),
            },
        ),
    );
    try expect_number(
        try property(rt, try property(rt, generated_hmac, "algorithm"), "length"),
        512,
    );
    const generated_raw = try await_value(
        rt,
        try method(rt, subtle, "exportKey", &.{ text(rt, "raw"), generated_hmac }),
    );
    try expect_number(try property(rt, generated_raw, "byteLength"), 64);
    const generated_short = try await_value(
        rt,
        try method(
            rt,
            subtle,
            "generateKey",
            &.{
                object_of(rt, &.{
                    .{ "name", text(rt, "HMAC") },
                    .{ "hash", text(rt, "SHA-512") },
                    .{ "length", number(256) },
                }),
                value_module.false_value,
                text_array_of(rt, &.{"sign"}),
            },
        ),
    );
    try expect_number(
        try property(rt, try property(rt, generated_short, "algorithm"), "length"),
        256,
    );
    try expect_bool(try property(rt, generated_short, "extractable"), false);
    for ([_]f64{ 128, 192, 256 }) |length| {
        const made = try await_value(
            rt,
            try method(
                rt,
                subtle,
                "generateKey",
                &.{
                    object_of(rt, &.{
                        .{ "name", text(rt, "AES-GCM") },
                        .{ "length", number(length) },
                    }),
                    value_module.true_value,
                    text_array_of(rt, &.{ "encrypt", "decrypt" }),
                },
            ),
        );
        try expect_number(
            try property(rt, try property(rt, made, "algorithm"), "length"),
            length,
        );
    }
    // Rejections: formats, usages, key lengths and algorithms.
    try expect_rejected(
        rt,
        try method(rt, subtle, "exportKey", &.{ text(rt, "raw"), password }),
        "InvalidAccessError",
        "key is not extractable",
    );
    try expect_rejected(
        rt,
        try method(rt, subtle, "exportKey", &.{ text(rt, "pkcs8"), hmac_key }),
        "NotSupportedError",
        "Unable to export HMAC secret key using pkcs8 format",
    );
    try expect_rejected(
        rt,
        try method(rt, subtle, "exportKey", &.{ text(rt, "spki"), hmac_key }),
        "NotSupportedError",
        null,
    );
    try expect_rejected(
        rt,
        try method(rt, subtle, "exportKey", &.{ text(rt, "bogus"), hmac_key }),
        "TypeError",
        null,
    );
    try expect_rejected(
        rt,
        try method(rt, subtle, "exportKey", &.{ text(rt, "raw"), object.create_plain_object(rt) }),
        "InvalidAccessError",
        null,
    );
    try expect_rejected(
        rt,
        try method(
            rt,
            subtle,
            "importKey",
            &.{
                text(rt, "bogus"),
                try uint8_of(rt, "key"),
                object_of(rt, &.{.{ "name", text(rt, "AES-GCM") }}),
                value_module.true_value,
                text_array_of(rt, &.{"encrypt"}),
            },
        ),
        "TypeError",
        null,
    );
    try expect_rejected(
        rt,
        try method(
            rt,
            subtle,
            "importKey",
            &.{
                text(rt, "pkcs8"),
                try uint8_of(rt, "key"),
                object_of(rt, &.{.{ "name", text(rt, "AES-GCM") }}),
                value_module.true_value,
                text_array_of(rt, &.{"encrypt"}),
            },
        ),
        "NotSupportedError",
        "Unable to import AES-GCM using pkcs8 format",
    );
    try expect_rejected(
        rt,
        try method(
            rt,
            subtle,
            "importKey",
            &.{
                text(rt, "jwk"),
                object.create_plain_object(rt),
                object_of(rt, &.{.{ "name", text(rt, "AES-GCM") }}),
                value_module.true_value,
                text_array_of(rt, &.{"encrypt"}),
            },
        ),
        "DataError",
        "Invalid JWK",
    );
    try expect_rejected(
        rt,
        try method(
            rt,
            subtle,
            "importKey",
            &.{
                text(rt, "raw"),
                try uint8_alloc(rt, 15, 7),
                object_of(rt, &.{.{ "name", text(rt, "AES-GCM") }}),
                value_module.true_value,
                text_array_of(rt, &.{"encrypt"}),
            },
        ),
        "DataError",
        "Invalid key length",
    );
    try expect_rejected(
        rt,
        try method(
            rt,
            subtle,
            "importKey",
            &.{
                text(rt, "raw"),
                try uint8_alloc(rt, 32, 7),
                object_of(rt, &.{.{ "name", text(rt, "AES-GCM") }}),
                value_module.true_value,
                text_array_of(rt, &.{}),
            },
        ),
        "SyntaxError",
        "Usages cannot be empty when importing a secret key.",
    );
    try expect_rejected(
        rt,
        try method(
            rt,
            subtle,
            "importKey",
            &.{
                text(rt, "raw"),
                try uint8_alloc(rt, 32, 7),
                object_of(rt, &.{.{ "name", text(rt, "AES-GCM") }}),
                value_module.true_value,
                text_array_of(rt, &.{"sign"}),
            },
        ),
        "SyntaxError",
        "Unsupported key usage for AES-GCM key",
    );
    try expect_rejected(
        rt,
        try method(
            rt,
            subtle,
            "importKey",
            &.{
                text(rt, "raw"),
                try uint8_alloc(rt, 32, 7),
                object_of(rt, &.{.{ "name", text(rt, "AES-GCM") }}),
                value_module.true_value,
                text(rt, "encrypt"),
            },
        ),
        "SyntaxError",
        "Usages must be an array",
    );
    try expect_rejected(
        rt,
        try method(
            rt,
            subtle,
            "importKey",
            &.{
                text(rt, "raw"),
                try uint8_of(rt, "key"),
                object_of(rt, &.{.{ "name", text(rt, "HMAC") }}),
                value_module.true_value,
                text_array_of(rt, &.{"sign"}),
            },
        ),
        "NotSupportedError",
        null,
    );
    try expect_rejected(
        rt,
        try method(
            rt,
            subtle,
            "importKey",
            &.{
                text(rt, "raw"),
                try uint8_of(rt, "key"),
                text(rt, "bogus"),
                value_module.true_value,
                text_array_of(rt, &.{"sign"}),
            },
        ),
        "NotSupportedError",
        null,
    );
    try expect_rejected(
        rt,
        try method(
            rt,
            subtle,
            "generateKey",
            &.{
                object_of(rt, &.{.{ "name", text(rt, "AES-GCM") }}),
                value_module.true_value,
                text_array_of(rt, &.{"encrypt"}),
            },
        ),
        "TypeError",
        "Failed to normalize algorithm: passed algorithm cannot be converted " ++
            "to 'AesKeyGenParams' because 'length' is required in 'AesKeyGenParams'.",
    );
    try expect_rejected(
        rt,
        try method(
            rt,
            subtle,
            "generateKey",
            &.{
                object_of(rt, &.{
                    .{ "name", text(rt, "AES-GCM") },
                    .{ "length", number(129) },
                }),
                value_module.true_value,
                text_array_of(rt, &.{"encrypt"}),
            },
        ),
        "OperationError",
        "AES key length must be 128, 192, or 256 bits",
    );
    try expect_rejected(
        rt,
        try method(
            rt,
            subtle,
            "generateKey",
            &.{
                object_of(rt, &.{.{ "name", text(rt, "HMAC") }}),
                value_module.true_value,
                text_array_of(rt, &.{"sign"}),
            },
        ),
        "NotSupportedError",
        null,
    );
    try expect_rejected(
        rt,
        try method(
            rt,
            subtle,
            "generateKey",
            &.{
                text(rt, "PBKDF2"),
                value_module.true_value,
                text_array_of(rt, &.{"deriveBits"}),
            },
        ),
        "NotSupportedError",
        null,
    );
}

//
// Checks subtle.encrypt and subtle.decrypt for AES-GCM, AES-CTR and
// AES-CBC against known values, with associated data and tag lengths,
// and their rejections.
//
test "subtle encrypt and decrypt" {
    var setup: Setup = undefined;
    try setup.init();
    defer setup.deinit();
    const rt = setup.rt;
    const subtle = try subtle_of(&setup);
    // AES-GCM with associated data appends the tag to the ciphertext.
    const gcm_key = try import_aes_key(&setup, "AES-GCM", 32);
    const gcm_algorithm = object_of(rt, &.{
        .{ "name", text(rt, "AES-GCM") },
        .{ "iv", try uint8_alloc(rt, 12, 3) },
        .{ "additionalData", try uint8_of(rt, "header") },
    });
    const sealed = try await_value(
        rt,
        try method(
            rt,
            subtle,
            "encrypt",
            &.{ gcm_algorithm, gcm_key, try uint8_of(rt, "secret text") },
        ),
    );
    try expect_hex(
        &setup,
        sealed,
        "569bc0713f5c7e361f3837781550dd4789068bb65cccb1f25b7c59",
    );
    const opened = try await_value(
        rt,
        try method(rt, subtle, "decrypt", &.{ gcm_algorithm, gcm_key, sealed }),
    );
    try expect_hex(&setup, opened, "7365637265742074657874");
    // A tag length of 64 bits appends eight tag bytes.
    const short_tag_algorithm = object_of(rt, &.{
        .{ "name", text(rt, "AES-GCM") },
        .{ "iv", try uint8_alloc(rt, 12, 3) },
        .{ "additionalData", try uint8_of(rt, "header") },
        .{ "tagLength", number(64) },
    });
    const short_sealed = try await_value(
        rt,
        try method(
            rt,
            subtle,
            "encrypt",
            &.{ short_tag_algorithm, gcm_key, try uint8_of(rt, "secret text") },
        ),
    );
    try expect_hex(&setup, short_sealed, "569bc0713f5c7e361f3837781550dd4789068b");
    const short_opened = try await_value(
        rt,
        try method(rt, subtle, "decrypt", &.{ short_tag_algorithm, gcm_key, short_sealed }),
    );
    try expect_hex(&setup, short_opened, "7365637265742074657874");
    // AES-CTR and AES-CBC give the cipher values of the same key and
    // initial vector.
    const ctr_key = try import_aes_key(&setup, "AES-CTR", 32);
    const ctr_algorithm = object_of(rt, &.{
        .{ "name", text(rt, "AES-CTR") },
        .{ "counter", try uint8_alloc(rt, 16, 3) },
        .{ "length", number(128) },
    });
    const ctr_sealed = try await_value(
        rt,
        try method(
            rt,
            subtle,
            "encrypt",
            &.{ ctr_algorithm, ctr_key, try uint8_of(rt, "secret text") },
        ),
    );
    try expect_hex(&setup, ctr_sealed, "0fe913ee79c5bda7c8f083");
    const ctr_opened = try await_value(
        rt,
        try method(rt, subtle, "decrypt", &.{ ctr_algorithm, ctr_key, ctr_sealed }),
    );
    try expect_hex(&setup, ctr_opened, "7365637265742074657874");
    const cbc_key = try import_aes_key(&setup, "AES-CBC", 32);
    const cbc_algorithm = object_of(rt, &.{
        .{ "name", text(rt, "AES-CBC") },
        .{ "iv", try uint8_alloc(rt, 16, 3) },
    });
    const cbc_sealed = try await_value(
        rt,
        try method(
            rt,
            subtle,
            "encrypt",
            &.{ cbc_algorithm, cbc_key, try uint8_of(rt, "secret text") },
        ),
    );
    try expect_hex(&setup, cbc_sealed, "aef564c7bd81cda33e0ecd097da8b787");
    const cbc_opened = try await_value(
        rt,
        try method(rt, subtle, "decrypt", &.{ cbc_algorithm, cbc_key, cbc_sealed }),
    );
    try expect_hex(&setup, cbc_opened, "7365637265742074657874");
    // Decrypting with other associated data, another initial vector or
    // a changed ciphertext rejects with OperationError, as does CBC
    // data with bad padding.
    const other_aad = object_of(rt, &.{
        .{ "name", text(rt, "AES-GCM") },
        .{ "iv", try uint8_alloc(rt, 12, 3) },
        .{ "additionalData", try uint8_of(rt, "other") },
    });
    try expect_rejected(
        rt,
        try method(rt, subtle, "decrypt", &.{ other_aad, gcm_key, sealed }),
        "OperationError",
        null,
    );
    const tampered = try uint8_of(rt, "\x56\x9b\xc0\x71\x3f\x5c\x7e\x36\x1f\x38\x37\x78\x15" ++
        "\x50\xdd\x47\x89\x06\x8b\xb6\x5c\xcc\xb1\xf2\x5b\x7c" ++
        "\x58");
    try expect_rejected(
        rt,
        try method(rt, subtle, "decrypt", &.{ gcm_algorithm, gcm_key, tampered }),
        "OperationError",
        null,
    );
    try expect_rejected(
        rt,
        try method(
            rt,
            subtle,
            "decrypt",
            &.{ cbc_algorithm, cbc_key, try uint8_alloc(rt, 16, 0) },
        ),
        "OperationError",
        null,
    );
    try expect_rejected(
        rt,
        try method(rt, subtle, "decrypt", &.{ gcm_algorithm, gcm_key, try uint8_of(rt, "short") }),
        "OperationError",
        null,
    );
    // A missing initial vector or counter, a bad initial vector length
    // and a bad tag length reject with node's errors.
    try expect_rejected(
        rt,
        try method(
            rt,
            subtle,
            "encrypt",
            &.{
                object_of(rt, &.{.{ "name", text(rt, "AES-GCM") }}),
                gcm_key,
                try uint8_of(rt, "secret text"),
            },
        ),
        "TypeError",
        "Failed to normalize algorithm: passed algorithm cannot be converted " ++
            "to 'AeadParams' because 'iv' is required in 'AeadParams'.",
    );
    try expect_rejected(
        rt,
        try method(
            rt,
            subtle,
            "encrypt",
            &.{
                object_of(rt, &.{.{ "name", text(rt, "AES-CTR") }}),
                ctr_key,
                try uint8_of(rt, "secret text"),
            },
        ),
        "TypeError",
        "Failed to normalize algorithm: passed algorithm cannot be converted " ++
            "to 'AesCtrParams' because 'counter' is required in 'AesCtrParams'.",
    );
    try expect_rejected(
        rt,
        try method(
            rt,
            subtle,
            "encrypt",
            &.{
                object_of(rt, &.{
                    .{ "name", text(rt, "AES-CBC") },
                    .{ "iv", try uint8_alloc(rt, 15, 3) },
                }),
                cbc_key,
                try uint8_of(rt, "secret text"),
            },
        ),
        "OperationError",
        "Invalid iv length",
    );
    try expect_rejected(
        rt,
        try method(
            rt,
            subtle,
            "encrypt",
            &.{
                object_of(rt, &.{
                    .{ "name", text(rt, "AES-GCM") },
                    .{ "iv", try uint8_alloc(rt, 12, 3) },
                    .{ "tagLength", number(40) },
                }),
                gcm_key,
                try uint8_of(rt, "secret text"),
            },
        ),
        "OperationError",
        "40 is not a valid AES-GCM tag length",
    );
    // A key without the usage, a key for another algorithm and an
    // algorithm that is not an AES cipher reject.
    const encrypt_only = try import_key(
        &setup,
        try uint8_alloc(rt, 32, 7),
        object_of(rt, &.{.{ "name", text(rt, "AES-GCM") }}),
        true,
        &.{"encrypt"},
    );
    try expect_rejected(
        rt,
        try method(rt, subtle, "decrypt", &.{ gcm_algorithm, encrypt_only, sealed }),
        "InvalidAccessError",
        null,
    );
    try expect_rejected(
        rt,
        try method(rt, subtle, "encrypt", &.{ gcm_algorithm, cbc_key, try uint8_of(rt, "x") }),
        "InvalidAccessError",
        null,
    );
    const hmac_key = try import_hmac_key(&setup, "SHA-256");
    try expect_rejected(
        rt,
        try method(
            rt,
            subtle,
            "encrypt",
            &.{ text(rt, "HMAC"), hmac_key, try uint8_of(rt, "x") },
        ),
        "NotSupportedError",
        null,
    );
    try expect_rejected(
        rt,
        try method(rt, subtle, "encrypt", &.{ gcm_algorithm, gcm_key, text(rt, "x") }),
        "TypeError",
        null,
    );
}

//
// Checks subtle.deriveBits and subtle.deriveKey for PBKDF2 and HKDF
// against known values, and their rejections.
//
test "subtle deriveBits and deriveKey" {
    var setup: Setup = undefined;
    try setup.init();
    defer setup.deinit();
    const rt = setup.rt;
    const subtle = try subtle_of(&setup);
    const password = try import_key(
        &setup,
        try uint8_of(rt, "password"),
        text(rt, "PBKDF2"),
        false,
        &.{ "deriveBits", "deriveKey" },
    );
    const pbkdf2_algorithm = object_of(rt, &.{
        .{ "name", text(rt, "PBKDF2") },
        .{ "salt", try uint8_of(rt, "salt") },
        .{ "iterations", number(1000) },
        .{ "hash", text(rt, "SHA-256") },
    });
    const derived = try await_value(
        rt,
        try method(
            rt,
            subtle,
            "deriveBits",
            &.{ pbkdf2_algorithm, password, number(256) },
        ),
    );
    try expect_hex(
        &setup,
        derived,
        "632c2812e46d4604102ba7618e9d6d7d2f8128f6266b4a03264d2a0460b7dcb3",
    );
    const derived_short = try await_value(
        rt,
        try method(rt, subtle, "deriveBits", &.{ pbkdf2_algorithm, password, number(128) }),
    );
    try expect_hex(&setup, derived_short, "632c2812e46d4604102ba7618e9d6d7d");
    const ikm = try import_key(
        &setup,
        try uint8_of(rt, "ikm"),
        text(rt, "HKDF"),
        false,
        &.{ "deriveBits", "deriveKey" },
    );
    const hkdf_algorithm = object_of(rt, &.{
        .{ "name", text(rt, "HKDF") },
        .{ "salt", try uint8_of(rt, "salt") },
        .{ "info", try uint8_of(rt, "info") },
        .{ "hash", text(rt, "SHA-256") },
    });
    const hkdf_derived = try await_value(
        rt,
        try method(rt, subtle, "deriveBits", &.{ hkdf_algorithm, ikm, number(256) }),
    );
    try expect_hex(
        &setup,
        hkdf_derived,
        "fe8f9615d2374c0d17f77d1aeaf408c2e75fe0466073d0def23c733e2f862dfd",
    );
    // With no length, deriveBits gives the hash length.
    const hkdf_default = try await_value(
        rt,
        try method(rt, subtle, "deriveBits", &.{ hkdf_algorithm, ikm }),
    );
    try expect_number(try property(rt, hkdf_default, "byteLength"), 32);
    try expect_hex(
        &setup,
        hkdf_default,
        "fe8f9615d2374c0d17f77d1aeaf408c2e75fe0466073d0def23c733e2f862dfd",
    );
    // deriveKey imports the derived bits as the key named.
    const derived_aes = try await_value(
        rt,
        try method(
            rt,
            subtle,
            "deriveKey",
            &.{
                pbkdf2_algorithm,
                password,
                object_of(rt, &.{
                    .{ "name", text(rt, "AES-GCM") },
                    .{ "length", number(256) },
                }),
                value_module.true_value,
                text_array_of(rt, &.{ "encrypt", "decrypt" }),
            },
        ),
    );
    try expect_text(
        rt,
        try property(rt, try property(rt, derived_aes, "algorithm"), "name"),
        "AES-GCM",
    );
    try expect_hex(
        &setup,
        try await_value(
            rt,
            try method(rt, subtle, "exportKey", &.{ text(rt, "raw"), derived_aes }),
        ),
        "632c2812e46d4604102ba7618e9d6d7d2f8128f6266b4a03264d2a0460b7dcb3",
    );
    const derived_hmac = try await_value(
        rt,
        try method(
            rt,
            subtle,
            "deriveKey",
            &.{
                hkdf_algorithm,
                ikm,
                object_of(rt, &.{
                    .{ "name", text(rt, "HMAC") },
                    .{ "hash", text(rt, "SHA-256") },
                }),
                value_module.true_value,
                text_array_of(rt, &.{ "sign", "verify" }),
            },
        ),
    );
    try expect_number(
        try property(rt, try property(rt, derived_hmac, "algorithm"), "length"),
        512,
    );
    // Rejections: missing options, zero iterations, a bad length, a
    // base key without the usage or for another algorithm, and a
    // derived algorithm jsn does not implement.
    try expect_rejected(
        rt,
        try method(
            rt,
            subtle,
            "deriveBits",
            &.{
                object_of(rt, &.{
                    .{ "name", text(rt, "PBKDF2") },
                    .{ "iterations", number(1000) },
                    .{ "hash", text(rt, "SHA-256") },
                }),
                password,
                number(256),
            },
        ),
        "TypeError",
        "Failed to normalize algorithm: passed algorithm cannot be converted " ++
            "to 'Pbkdf2Params' because 'salt' is required in 'Pbkdf2Params'.",
    );
    try expect_rejected(
        rt,
        try method(
            rt,
            subtle,
            "deriveBits",
            &.{
                object_of(rt, &.{
                    .{ "name", text(rt, "PBKDF2") },
                    .{ "salt", try uint8_of(rt, "salt") },
                    .{ "hash", text(rt, "SHA-256") },
                }),
                password,
                number(256),
            },
        ),
        "TypeError",
        null,
    );
    try expect_rejected(
        rt,
        try method(
            rt,
            subtle,
            "deriveBits",
            &.{
                object_of(rt, &.{
                    .{ "name", text(rt, "PBKDF2") },
                    .{ "salt", try uint8_of(rt, "salt") },
                    .{ "iterations", number(0) },
                    .{ "hash", text(rt, "SHA-256") },
                }),
                password,
                number(256),
            },
        ),
        "OperationError",
        "iterations cannot be zero",
    );
    try expect_rejected(
        rt,
        try method(
            rt,
            subtle,
            "deriveBits",
            &.{
                object_of(rt, &.{
                    .{ "name", text(rt, "HKDF") },
                    .{ "salt", try uint8_of(rt, "salt") },
                    .{ "hash", text(rt, "SHA-256") },
                }),
                ikm,
                number(256),
            },
        ),
        "TypeError",
        "Failed to normalize algorithm: passed algorithm cannot be converted " ++
            "to 'HkdfParams' because 'info' is required in 'HkdfParams'.",
    );
    try expect_rejected(
        rt,
        try method(rt, subtle, "deriveBits", &.{ pbkdf2_algorithm, password, number(100) }),
        "OperationError",
        "Invalid length",
    );
    try expect_rejected(
        rt,
        try method(rt, subtle, "deriveBits", &.{ pbkdf2_algorithm, password, number(0) }),
        "OperationError",
        "Invalid length",
    );
    try expect_rejected(
        rt,
        try method(rt, subtle, "deriveBits", &.{ hkdf_algorithm, password, number(256) }),
        "InvalidAccessError",
        null,
    );
    const bits_only = try import_key(
        &setup,
        try uint8_of(rt, "password"),
        text(rt, "PBKDF2"),
        false,
        &.{"deriveBits"},
    );
    try expect_rejected(
        rt,
        try method(
            rt,
            subtle,
            "deriveKey",
            &.{
                pbkdf2_algorithm,
                bits_only,
                object_of(rt, &.{
                    .{ "name", text(rt, "AES-GCM") },
                    .{ "length", number(256) },
                }),
                value_module.true_value,
                text_array_of(rt, &.{"encrypt"}),
            },
        ),
        "InvalidAccessError",
        null,
    );
    try expect_rejected(
        rt,
        try method(
            rt,
            subtle,
            "deriveKey",
            &.{
                pbkdf2_algorithm,
                password,
                text(rt, "bogus"),
                value_module.true_value,
                text_array_of(rt, &.{"encrypt"}),
            },
        ),
        "NotSupportedError",
        null,
    );
    try expect_rejected(
        rt,
        try method(
            rt,
            subtle,
            "deriveBits",
            &.{ pbkdf2_algorithm, object.create_plain_object(rt), number(256) },
        ),
        "InvalidAccessError",
        null,
    );
}

//
// Checks subtle.wrapKey and subtle.unwrapKey with AES-KW and AES-GCM,
// SubtleCrypto.supports, the operations that reject with
// NotSupportedError, and the Crypto, SubtleCrypto and CryptoKey
// globals.
//
test "subtle wrapKey, supports and the web crypto globals" {
    var setup: Setup = undefined;
    try setup.init();
    defer setup.deinit();
    const rt = setup.rt;
    const subtle = try subtle_of(&setup);
    const wrapping = try import_key(
        &setup,
        try uint8_alloc(rt, 32, 7),
        object_of(rt, &.{.{ "name", text(rt, "AES-KW") }}),
        true,
        &.{ "wrapKey", "unwrapKey" },
    );
    const inner = try import_key(
        &setup,
        try uint8_alloc(rt, 16, 9),
        object_of(rt, &.{.{ "name", text(rt, "AES-GCM") }}),
        true,
        &.{ "encrypt", "decrypt" },
    );
    const wrapped = try await_value(
        rt,
        try method(
            rt,
            subtle,
            "wrapKey",
            &.{ text(rt, "raw"), inner, wrapping, text(rt, "AES-KW") },
        ),
    );
    try expect_hex(&setup, wrapped, "0740e6e2fb836ccf5adec0b4b79d6d4160c6b5c3936b1bcd");
    const unwrapped = try await_value(
        rt,
        try method(
            rt,
            subtle,
            "unwrapKey",
            &.{
                text(rt, "raw"),
                wrapped,
                wrapping,
                text(rt, "AES-KW"),
                object_of(rt, &.{.{ "name", text(rt, "AES-GCM") }}),
                value_module.true_value,
                text_array_of(rt, &.{ "encrypt", "decrypt" }),
            },
        ),
    );
    try expect_hex(
        &setup,
        try await_value(
            rt,
            try method(rt, subtle, "exportKey", &.{ text(rt, "raw"), unwrapped }),
        ),
        "09090909090909090909090909090909",
    );
    // Wrapping with AES-GCM, in raw and JWK forms.
    const gcm_wrapping = try import_key(
        &setup,
        try uint8_alloc(rt, 32, 7),
        object_of(rt, &.{.{ "name", text(rt, "AES-GCM") }}),
        true,
        &.{ "wrapKey", "unwrapKey" },
    );
    const gcm_algorithm = object_of(rt, &.{
        .{ "name", text(rt, "AES-GCM") },
        .{ "iv", try uint8_alloc(rt, 12, 1) },
    });
    const gcm_wrapped = try await_value(
        rt,
        try method(
            rt,
            subtle,
            "wrapKey",
            &.{ text(rt, "raw"), inner, gcm_wrapping, gcm_algorithm },
        ),
    );
    try expect_hex(
        &setup,
        gcm_wrapped,
        "7fe880be99b6e507d8ddd528793e79388c42c3dcbf127bab48e160c46f5b12d6",
    );
    const gcm_unwrapped = try await_value(
        rt,
        try method(
            rt,
            subtle,
            "unwrapKey",
            &.{
                text(rt, "raw"),
                gcm_wrapped,
                gcm_wrapping,
                gcm_algorithm,
                object_of(rt, &.{.{ "name", text(rt, "AES-GCM") }}),
                value_module.true_value,
                text_array_of(rt, &.{ "encrypt", "decrypt" }),
            },
        ),
    );
    try expect_hex(
        &setup,
        try await_value(
            rt,
            try method(rt, subtle, "exportKey", &.{ text(rt, "raw"), gcm_unwrapped }),
        ),
        "09090909090909090909090909090909",
    );
    const jwk_wrapped = try await_value(
        rt,
        try method(
            rt,
            subtle,
            "wrapKey",
            &.{ text(rt, "jwk"), inner, gcm_wrapping, gcm_algorithm },
        ),
    );
    const jwk_unwrapped = try await_value(
        rt,
        try method(
            rt,
            subtle,
            "unwrapKey",
            &.{
                text(rt, "jwk"),
                jwk_wrapped,
                gcm_wrapping,
                gcm_algorithm,
                object_of(rt, &.{.{ "name", text(rt, "AES-GCM") }}),
                value_module.true_value,
                text_array_of(rt, &.{ "encrypt", "decrypt" }),
            },
        ),
    );
    try expect_hex(
        &setup,
        try await_value(
            rt,
            try method(rt, subtle, "exportKey", &.{ text(rt, "raw"), jwk_unwrapped }),
        ),
        "09090909090909090909090909090909",
    );
    // A changed wrapped key and a wrapping key without the usage
    // reject.
    const tampered = try uint8_of(
        rt,
        "\x07\x40\xe6\xe2\xfb\x83\x6c\xcf\x5a\xde\xc0\xb4\xb7" ++
            "\x9d\x6d\x41\x60\xc6\xb5\xc3\x93\x6b\x1b\xcc",
    );
    try expect_rejected(
        rt,
        try method(
            rt,
            subtle,
            "unwrapKey",
            &.{
                text(rt, "raw"),
                tampered,
                wrapping,
                text(rt, "AES-KW"),
                object_of(rt, &.{.{ "name", text(rt, "AES-GCM") }}),
                value_module.true_value,
                text_array_of(rt, &.{"encrypt"}),
            },
        ),
        "OperationError",
        null,
    );
    const encrypt_key = try import_aes_key(&setup, "AES-GCM", 32);
    try expect_rejected(
        rt,
        try method(
            rt,
            subtle,
            "wrapKey",
            &.{ text(rt, "raw"), inner, encrypt_key, gcm_algorithm },
        ),
        "InvalidAccessError",
        null,
    );
    // SubtleCrypto.supports gives true for the operations and
    // algorithms jsn implements and false for others.
    const subtle_class = try node_shared.read_global(rt, "SubtleCrypto");
    const supports_cases = [_]struct { []const u8, []const u8, bool }{
        .{ "digest", "SHA-256", true },
        .{ "digest", "MD5", false },
        .{ "sign", "HMAC", true },
        .{ "verify", "HMAC", true },
        .{ "encrypt", "AES-GCM", true },
        .{ "decrypt", "AES-CBC", true },
        .{ "generateKey", "AES-CTR", true },
        .{ "deriveBits", "PBKDF2", true },
        .{ "deriveKey", "HKDF", true },
        .{ "importKey", "AES-KW", true },
        .{ "exportKey", "HMAC", true },
        .{ "wrapKey", "AES-KW", true },
        .{ "unwrapKey", "AES-GCM", true },
        .{ "bogus", "SHA-256", false },
        .{ "digest", "bogus", false },
    };
    for (supports_cases) |case| {
        try expect_bool(
            try method(
                rt,
                subtle_class,
                "supports",
                &.{ text(rt, case[0]), text(rt, case[1]) },
            ),
            case[2],
        );
    }
    try expect_bool(
        try method(rt, subtle_class, "supports", &.{ number(1), text(rt, "SHA-256") }),
        false,
    );
    // The asymmetric operations reject with NotSupportedError.
    for ([_][]const u8{
        "getPublicKey", "encapsulateBits", "encapsulateKey",
        "decapsulateBits", "decapsulateKey",
    }) |name| {
        try expect_rejected(
            rt,
            try method(rt, subtle, name, &.{ object.create_plain_object(rt),
                object.create_plain_object(rt) }),
            "NotSupportedError",
            "The operation is not supported in jsn yet",
        );
    }
    // The globals: Crypto, SubtleCrypto and CryptoKey are illegal to
    // construct, their prototypes hold node's methods, and the crypto
    // object is an instance of Crypto holding the subtle instance.
    for ([_][]const u8{ "Crypto", "SubtleCrypto", "CryptoKey" }) |name| {
        const class = try node_shared.read_global(rt, name);
        try expect_text(rt, try property(rt, class, "name"), name);
        try expect_number(try property(rt, class, "length"), 0);
        try expect_error(
            rt,
            outcome_of_construct(rt, class, &.{}),
            "TypeError",
            "ERR_ILLEGAL_CONSTRUCTOR",
            null,
        );
    }
    const crypto_class = try node_shared.read_global(rt, "Crypto");
    const webcrypto = try property(rt, setup.crypto, "webcrypto");
    try testing.expect(try is_instance(rt, webcrypto, crypto_class));
    try testing.expect(try is_instance(rt, subtle, subtle_class));
    const crypto_key_class = try node_shared.read_global(rt, "CryptoKey");
    const hmac_key = try import_hmac_key(&setup, "SHA-256");
    try testing.expect(try is_instance(rt, hmac_key, crypto_key_class));
    const object_global = try node_shared.read_global(rt, "Object");
    const to_string = try property(rt, try property(rt, object_global, "prototype"), "toString");
    try expect_text(rt, try function.call(rt, to_string, webcrypto, &.{}), "[object Crypto]");
    try expect_text(rt, try function.call(rt, to_string, subtle, &.{}), "[object SubtleCrypto]");
    try expect_text(rt, try function.call(rt, to_string, hmac_key, &.{}), "[object CryptoKey]");
    const subtle_prototype = try property(rt, subtle_class, "prototype");
    const subtle_methods = [_]struct { []const u8, f64 }{
        .{ "encrypt", 3 },
        .{ "decrypt", 3 },
        .{ "sign", 3 },
        .{ "verify", 4 },
        .{ "digest", 2 },
        .{ "generateKey", 3 },
        .{ "deriveKey", 5 },
        .{ "deriveBits", 2 },
        .{ "importKey", 5 },
        .{ "exportKey", 2 },
        .{ "wrapKey", 4 },
        .{ "unwrapKey", 7 },
    };
    for (subtle_methods) |case| {
        const held = try property(rt, subtle_prototype, case[0]);
        try testing.expect(object.is_callable(held));
        try expect_text(rt, try property(rt, held, "name"), case[0]);
        try expect_number(try property(rt, held, "length"), case[1]);
    }
    const crypto_prototype = try property(rt, crypto_class, "prototype");
    for ([_]struct { []const u8, f64 }{
        .{ "getRandomValues", 1 },
        .{ "randomUUID", 0 },
    }) |case| {
        const held = try property(rt, crypto_prototype, case[0]);
        try expect_text(rt, try property(rt, held, "name"), case[0]);
        try expect_number(try property(rt, held, "length"), case[1]);
    }
}
