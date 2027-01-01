//
// Implements node:crypto and the Web Crypto globals in Zig: hashes, HMACs,
// ciphers, key derivation, random values, secret keys and the subtle crypto
// operations over HMAC, AES and the PBKDF2 and HKDF key derivations. The
// algorithms themselves are in node-crypto-core.zig, over Zig's standard
// library cryptography; this file is the JavaScript surface node gives, in
// node's order with node's names, lengths and errors. Random bytes come from
// the platform layer. The asymmetric key operations (RSA, EC, Diffie-Hellman,
// X.509 and the rest) are not implemented yet: their functions and classes
// exist with node's names and lengths and throw ERR_NOT_IMPLEMENTED, as
// docs/crypto.md records. node-modules.zig evaluates the module by calling
// evaluate_crypto here, and the globals module by calling
// evaluate_crypto_globals. docs/node-modules.md explains how built-in
// modules work.
//

const std = @import("std");
const array_module = @import("../array.zig");
const conversions = @import("../conversions.zig");
const core = @import("node-crypto-core.zig");
const crypto_argon2 = @import("node-crypto-argon2.zig");
const crypto_dh = @import("node-crypto-dh.zig");
const crypto_ecdh = @import("node-crypto-ecdh.zig");
const ec_curves = @import("node-crypto-ec-curves.zig");
const crypto_prime = @import("node-crypto-prime.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const node_buffer = @import("node-buffer.zig");
const node_modules = @import("node-modules.zig");
const native_resource = @import("../native-resource.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const platform_module = @import("../platform.zig");
const promise = @import("../promise.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const attribute = property_table.attribute;
const false_value = value_module.false_value;
const null_value = value_module.null_value;
const true_value = value_module.true_value;
const undefined_value = value_module.undefined_value;

//
// The names node:crypto exports besides the default export, in the order the
// default export object holds them, which is the order evaluate_crypto fills
// their cells in. The deprecated fips, prng, pseudoRandomBytes and rng are
// left out, as node deprecates them (DEP0093, DEP0115, DEP0116).
//
// Labels, which name nothing, so each function is kept only when something else names it
// (define_module_function).
pub const export_names = node_shared.labels(&.{
    "argon2",           "argon2Sync",       "checkPrime",       "checkPrimeSync",
    "createCipheriv",   "createDecipheriv", "createDiffieHellman",
    "createDiffieHellmanGroup", "createECDH", "createHash",     "createHmac",
    "createMac",        "createPrivateKey", "createPublicKey",  "createSecretKey",
    "createSign",       "createVerify",     "diffieHellman",    "generatePrime",
    "generatePrimeSync", "getCiphers",      "getCipherInfo",    "getCurves",
    "getDiffieHellman", "getHashes",        "getMacs",          "hkdf",
    "hkdfSync",         "parsePKCS12",      "pbkdf2",           "pbkdf2Sync",
    "generateKeyPair",  "generateKeyPairSync", "generateKey",   "generateKeySync",
    "privateDecrypt",   "privateEncrypt",   "publicDecrypt",    "publicEncrypt",
    "randomBytes",      "randomFill",       "randomFillSync",   "randomInt",
    "randomUUID",       "randomUUIDv7",     "scrypt",           "scryptSync",
    "sign",             "setEngine",        "timingSafeEqual",  "getFips",
    "setFips",          "verify",           "hash",             "encapsulate",
    "decapsulate",      "Certificate",      "Cipheriv",         "Decipheriv",
    "DiffieHellman",    "DiffieHellmanGroup", "ECDH",           "Hash",
    "Hmac",             "KeyObject",        "Sign",             "Verify",
    "X509Certificate",  "secureHeapUsed",   "constants",        "webcrypto",
    "subtle",           "getRandomValues",
});

//
// Makes a record: a null-prototype object holding named fields, which is how
// this module keeps instance state and queued work where JavaScript code
// cannot reach it.
//
pub fn make_record(rt: *Runtime) Value {
    const record = object.create_object(rt, null_value);
    assert(value_module.is_object(record));
    assert(object.get_prototype_of(rt, record) catch unreachable == null_value);
    return record;
}

//
// Returns field `name` of record `record`, or undefined when the record holds
// no field of that name.
//
pub fn field(rt: *Runtime, record: Value, name: []const u8) Value {
    assert(name.len > 0);
    assert(value_module.is_object(record));
    const value = object.get_property(rt, record, define.key_of(rt, name)) catch unreachable;
    assert(value != value_module.empty_value);
    return value;
}

//
// Stores `value` in field `name` of record `record`, replacing any value held
// there.
//
pub fn set_field(rt: *Runtime, record: Value, name: []const u8, value: Value) void {
    assert(name.len > 0);
    assert(value_module.is_object(record));
    node_shared.define_data(rt, record, name, value, attribute.default_data);
    assert(field(rt, record, name) == value);
}

//
// Returns whether field `name` of record `record` holds true.
//
pub fn field_bool(rt: *Runtime, record: Value, name: []const u8) bool {
    assert(name.len > 0);
    const value = field(rt, record, name);
    assert(value == undefined_value or value_module.is_boolean(value));
    return value == true_value;
}

//
// Stores `value` as a boolean in field `name` of record `record`.
//
pub fn set_field_bool(rt: *Runtime, record: Value, name: []const u8, value: bool) void {
    assert(name.len > 0);
    var held = false_value;
    if (value) {
        held = true_value;
    }
    set_field(rt, record, name, held);
    assert(field_bool(rt, record, name) == value);
}

//
// Returns field `name` of record `record` as a number, or zero when the
// record holds no number there.
//
pub fn field_number(rt: *Runtime, record: Value, name: []const u8) f64 {
    assert(name.len > 0);
    const value = field(rt, record, name);
    if (!value_module.is_number(value)) {
        return 0;
    }
    const number = value_module.to_number_unchecked(value);
    assert(!std.math.isNan(number));
    return number;
}

//
// Stores `value` as a number in field `name` of record `record`.
//
pub fn set_field_number(rt: *Runtime, record: Value, name: []const u8, value: f64) void {
    assert(name.len > 0);
    assert(!std.math.isNan(value));
    set_field(rt, record, name, value_module.from_number(value));
    assert(field_number(rt, record, name) == value);
}

//
// Returns whether field `name` of record `record` holds the text `text`.
//
pub fn field_is_text(rt: *Runtime, record: Value, name: []const u8, words: []const u8) bool {
    assert(name.len > 0);
    assert(words.len > 0);
    const value = field(rt, record, name);
    if (!value_module.is_string(value)) {
        return false;
    }
    return string.equals_latin1(rt, value, words);
}

//
// Returns property `name` of `target`, as reading it in JavaScript does.
//
pub fn property(rt: *Runtime, target: Value, name: []const u8) Thrown!Value {
    assert(name.len > 0);
    assert(value_module.is_object(target) or value_module.is_string(target));
    return node_shared.property(rt, target, name);
}

//
// Returns property `name` of `target`, or undefined when `target` is
// undefined or null, as an optional chain read does.
//
pub fn optional_property(rt: *Runtime, target: Value, name: []const u8) Thrown!Value {
    assert(name.len > 0);
    if (value_module.is_nullish(target)) {
        return undefined_value;
    }
    return node_shared.property(rt, target, name);
}

//
// Assigns `value` to property `name` of `target`, as an assignment in
// JavaScript does.
//
pub fn set_property(rt: *Runtime, target: Value, name: []const u8, value: Value) Thrown!void {
    assert(name.len > 0);
    assert(value_module.is_object(target));
    try object.set_property(rt, target, define.key_of(rt, name), value);
}

//
// Calls property `name` of `target` with `target` as `this` and `arguments`,
// as a method call in JavaScript does, and returns what it returns.
//
pub fn call_method(
    rt: *Runtime,
    target: Value,
    name: []const u8,
    arguments: []const Value,
) Thrown!Value {
    assert(name.len > 0);
    assert(value_module.is_object(target));
    return node_shared.call_method(rt, target, name, arguments);
}

//
// Calls `callee` with `this` and `arguments` and returns what it returns.
//
pub fn call_value(
    rt: *Runtime,
    callee: Value,
    this: Value,
    arguments: []const Value,
) Thrown!Value {
    assert(value_module.is_object(callee));
    assert(this != value_module.empty_value);
    return function.call(rt, callee, this, arguments);
}

//
// Returns whether `value` is a function, as `typeof value === "function"`
// does.
//
pub fn is_function(value: Value) bool {
    assert(value != value_module.empty_value);
    assert(value != value_module.exception_value);
    if (!value_module.is_object(value)) {
        return false;
    }
    return object.is_callable(value);
}

//
// Makes a function holding `held` in its first slot, as a closure in node's
// JavaScript held its variables. It is not constructible and has no
// prototype, as an arrow function or a method is.
//
pub fn make_closure(
    rt: *Runtime,
    comptime body: define.NativeBody,
    name: []const u8,
    length: u32,
    held: Value,
) Value {
    assert(value_module.is_object(held));
    const made = define.create_function(rt, body, node_shared.text_value(rt, name), length);
    define.slots_of(made)[0] = held;
    assert(define.slots_of(made)[0] == held);
    return made;
}

//
// Returns the record a closure was made with, from its first slot.
//
pub fn held_of(call: *const NativeCall) Value {
    assert(value_module.is_object(call.callee));
    const held = define.slots_of(call.callee)[0];
    assert(value_module.is_object(held));
    return held;
}

//
// Returns the shared state a module function was made with, from its first
// slot.
//
pub fn state_of(call: *const NativeCall) Value {
    assert(value_module.is_object(call.callee));
    const state = define.slots_of(call.callee)[0];
    assert(value_module.is_object(state));
    return state;
}

//
// Stops the program for want of memory, as the runtime does when an
// allocation it cannot report fails.
//
pub fn out_of_memory(rt: *Runtime) noreturn {
    assert(rt.platform.os == .linux or rt.platform.os == .macos or
        rt.platform.os == .windows);
    runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
}

//
// Returns the text of a string value as UTF-8 bytes in a list the caller
// frees, with each lone surrogate replaced, as node converts a string for a
// hash or a key.
//
pub fn text_bytes(rt: *Runtime, value: Value) std.ArrayList(u8) {
    assert(value_module.is_string(value));
    const gpa = runtime_state.system_allocator(rt);
    var bytes: std.ArrayList(u8) = .empty;
    string.append_utf8(rt, &bytes, gpa, value, true) catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
    assert(bytes.items.len > 0 or string.length_of(value) == 0);
    return bytes;
}

//
// Returns the string of `text`, a Latin-1 string value of the module's own
// words.
//
pub fn text(rt: *Runtime, words: []const u8) Value {
    const made = node_shared.text_value(rt, words);
    assert(value_module.is_string(made));
    return made;
}

//
// Returns the string of a built message, whose text the caller frees.
//
pub fn message_value(rt: *Runtime, message: *errors.MessageText) Value {
    assert(message.items.len > 0);
    const made = string.string_from_wtf8(rt, message.items);
    assert(value_module.is_string(made));
    return made;
}

//
// Throws node's ERR_INVALID_ARG_VALUE in its must-be-one-of form, naming
// `name`, the choices text and the received value in node's short form.
//
pub fn throw_invalid_arg_value_one_of(
    rt: *Runtime,
    name: []const u8,
    choices: []const u8,
    value: Value,
) Thrown {
    assert(name.len > 0);
    assert(choices.len > 0);
    var message: errors.MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    errors.append_text(rt, &message, "The property '");
    errors.append_text(rt, &message, name);
    errors.append_text(rt, &message, "' must be one of: ");
    errors.append_text(rt, &message, choices);
    errors.append_text(rt, &message, ". Received ");
    append_received_short(rt, &message, value);
    const made = make_coded_error(
        rt,
        "TypeError",
        "ERR_INVALID_ARG_VALUE",
        "Invalid value",
    ) catch return runtime_state.throw_value(rt, undefined_value);
    set_property(rt, made, "message", message_value(rt, &message)) catch {
        return runtime_state.throw_value(rt, made);
    };
    return runtime_state.throw_value(rt, made);
}

//
// Appends a value in the short form node's invalid-value errors use: a
// string quoted, a number as its digits, undefined as its name.
//
pub fn append_received_short(rt: *Runtime, message: *errors.MessageText, value: Value) void {
    assert(value != value_module.empty_value);
    if (value_module.is_string(value)) {
        errors.append_text(rt, message, "'");
        errors.append_string(rt, message, value);
        errors.append_text(rt, message, "'");
        return;
    }
    if (value_module.is_number(value)) {
        var digits: [40]u8 = undefined;
        const written = std.fmt.bufPrint(
            &digits,
            "{d}",
            .{value_module.to_number_unchecked(value)},
        );
        errors.append_text(rt, message, written catch unreachable);
        return;
    }
    if (value == undefined_value) {
        errors.append_text(rt, message, "undefined");
        return;
    }
    errors.append_value(rt, message, value);
}

//
// Throws the ERR_INVALID_ARG_TYPE error for argument `name`, which had to be
// `expected` and was `received`, through the constructor node:internal/errors
// gives, which the shared state holds.
//
pub fn throw_invalid_arg_type(
    rt: *Runtime,
    state: Value,
    name: []const u8,
    expected: Value,
    received: Value,
) Thrown {
    assert(name.len > 0);
    assert(value_module.is_object(state));
    const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_TYPE");
    return node_shared.throw_node_error(rt, constructor, &.{ text(rt, name), expected, received });
}

//
// Throws the ERR_OUT_OF_RANGE error for `name`, which had to be in `range`
// and was `received`, through the constructor node:internal/errors gives.
//
pub fn throw_out_of_range(
    rt: *Runtime,
    state: Value,
    name: []const u8,
    range: []const u8,
    received: Value,
) Thrown {
    assert(name.len > 0);
    assert(range.len > 0);
    const constructor = try node_shared.state_get(rt, state, "ERR_OUT_OF_RANGE");
    return node_shared.throw_node_error(
        rt,
        constructor,
        &.{ text(rt, name), text(rt, range), received },
    );
}

//
// Makes an error of the kind `kind` names, such as Error, TypeError or
// RangeError, with `message` and the code property `code` when it is not
// empty, as node's crypto errors carry their code on a plain error.
//
pub fn make_coded_error(
    rt: *Runtime,
    kind: []const u8,
    code: []const u8,
    message: []const u8,
) Thrown!Value {
    assert(kind.len > 0);
    assert(message.len > 0);
    const constructor = try node_shared.read_global(rt, kind);
    const made = try function.construct(
        rt,
        constructor,
        &.{text(rt, message)},
        constructor,
    );
    assert(value_module.is_object(made));
    if (code.len > 0) {
        try set_property(rt, made, "code", text(rt, code));
    }
    return made;
}

//
// Throws an error of the kind `kind` names with `message` and code `code`.
//
pub fn throw_coded_error(
    rt: *Runtime,
    kind: []const u8,
    code: []const u8,
    message: []const u8,
) Thrown {
    assert(kind.len > 0);
    const made = try make_coded_error(rt, kind, code, message);
    assert(value_module.is_object(made));
    return runtime_state.throw_value(rt, made);
}

//
// Throws the error an operation node:crypto does not implement yet gives, so
// a program using one fails with a named error rather than a wrong result.
//
pub fn throw_not_implemented(rt: *Runtime, what: []const u8) Thrown {
    assert(what.len > 0);
    var message: errors.MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    errors.append_text(rt, &message, what);
    errors.append_text(rt, &message, " is not implemented in jsn yet");
    const made = try make_coded_error(rt, "Error", "ERR_NOT_IMPLEMENTED", what);
    const words = message_value(rt, &message);
    try set_property(rt, made, "message", words);
    return runtime_state.throw_value(rt, made);
}

//
// Makes a DOMException with `name` and `message`, through the constructor
// the shared state holds, as the Web Crypto operations reject with.
//
pub fn make_dom_exception(
    rt: *Runtime,
    state: Value,
    name: []const u8,
    message: []const u8,
) Thrown!Value {
    assert(name.len > 0);
    return make_dom_exception_words(rt, state, name, text(rt, message));
}

//
// Makes a DOMException with `name` and the message string `words`, for a
// message built from parts. The message property is read-only, so it goes
// through the constructor.
//
pub fn make_dom_exception_words(
    rt: *Runtime,
    state: Value,
    name: []const u8,
    words: Value,
) Thrown!Value {
    assert(name.len > 0);
    assert(value_module.is_string(words));
    const constructor = try node_shared.state_get(rt, state, "DOMException");
    const made = try function.construct(
        rt,
        constructor,
        &.{ words, text(rt, name) },
        constructor,
    );
    assert(value_module.is_object(made));
    return made;
}

//
// Returns a promise resolved with `value`, through the global Promise read
// at call time.
//
pub fn promise_resolve_value(rt: *Runtime, value: Value) Thrown!Value {
    assert(value != value_module.empty_value);
    const promise_global = try node_shared.read_global(rt, "Promise");
    const made = try call_method(rt, promise_global, "resolve", &.{value});
    assert(value_module.is_object(made));
    return made;
}

//
// Returns a promise rejected with `reason`, through the global Promise read
// at call time.
//
pub fn promise_reject_value(rt: *Runtime, reason: Value) Thrown!Value {
    assert(reason != value_module.empty_value);
    const promise_global = try node_shared.read_global(rt, "Promise");
    const made = try call_method(rt, promise_global, "reject", &.{reason});
    assert(value_module.is_object(made));
    return made;
}

//
// Returns the Buffer constructor: the one node:crypto evaluation put in the
// state, or the Buffer global when a program reached crypto through the
// globals alone and named Buffer too.
//
pub fn buffer_constructor(rt: *Runtime, state: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const held = try node_shared.state_get(rt, state, "Buffer");
    if (value_module.is_object(held)) {
        return held;
    }
    const made = try node_shared.read_global(rt, "Buffer");
    assert(object.is_callable(made));
    return made;
}

//
// Returns a Buffer holding `bytes`, through Buffer.from of their latin1 text,
// as the other native modules make one.
//
pub fn buffer_from_bytes(rt: *Runtime, state: Value, bytes: []const u8) Thrown!Value {
    assert(value_module.is_object(state));
    const buffer = try buffer_constructor(rt, state);
    const words = string.string_from_latin1(rt, bytes);
    const made = try call_method(rt, buffer, "from", &.{ words, text(rt, "latin1") });
    assert(value_module.is_object(made));
    return made;
}

//
// Returns an ArrayBuffer holding `bytes`, through the global ArrayBuffer and
// a Uint8Array over it, as the Web Crypto operations give their results.
//
pub fn array_buffer_from_bytes(rt: *Runtime, bytes: []const u8) Thrown!Value {
    assert(bytes.len <= 0x7fff_ffff);
    const array_buffer = try node_shared.read_global(rt, "ArrayBuffer");
    const length = value_module.from_number(@floatFromInt(bytes.len));
    const made = try function.construct(rt, array_buffer, &.{length}, array_buffer);
    const uint8 = try node_shared.read_global(rt, "Uint8Array");
    const view = try function.construct(rt, uint8, &.{made}, uint8);
    const target = try node_buffer.bytes_argument(rt, view);
    assert(target.len == bytes.len);
    @memcpy(target, bytes);
    assert(value_module.is_object(made));
    return made;
}

//
// Returns whether `value` is a Buffer, TypedArray, DataView or ArrayBuffer, as
// copy_view_bytes tells one, freeing the copy it makes.
//
pub fn holds_view_bytes(rt: *Runtime, value: Value) bool {
    var bytes = copy_view_bytes(rt, value) orelse return false;
    bytes.deinit(runtime_state.system_allocator(rt));
    return true;
}

//
// Returns the bytes `value` holds as a Buffer, TypedArray, DataView or
// ArrayBuffer, in a list the caller frees, or null when it is none of those.
// The bytes are copied, so later mutation of the value cannot change them.
//
pub fn copy_view_bytes(rt: *Runtime, value: Value) ?std.ArrayList(u8) {
    assert(value != value_module.empty_value);
    if (!value_module.is_object(value)) {
        return null;
    }
    const held = node_buffer.bytes_argument(rt, value) catch {
        _ = promise.take_exception(rt);
        return null;
    };
    const gpa = runtime_state.system_allocator(rt);
    var bytes: std.ArrayList(u8) = .empty;
    bytes.appendSlice(gpa, held) catch out_of_memory(rt);
    assert(bytes.items.len == held.len);
    return bytes;
}

//
// Returns the bytes of a string in the encoding `encoding` names, through
// Buffer.from, in a list the caller frees. An encoding Buffer does not know
// gives the utf8 bytes, as node's hash update does with one.
//
pub fn string_in_encoding(
    rt: *Runtime,
    state: Value,
    value: Value,
    encoding: Value,
) Thrown!std.ArrayList(u8) {
    assert(value_module.is_string(value));
    const buffer = try buffer_constructor(rt, state);
    var made: Value = undefined;
    if (value_module.is_string(encoding)) {
        made = call_method(rt, buffer, "from", &.{ value, encoding }) catch blk: {
            _ = promise.take_exception(rt);
            break :blk try call_method(rt, buffer, "from", &.{value});
        };
    } else {
        made = try call_method(rt, buffer, "from", &.{value});
    }
    const bytes = copy_view_bytes(rt, made).?;
    assert(bytes.items.len <= 0x7fff_ffff);
    return bytes;
}

//
// Returns the bytes a data argument holds: a string in `encoding`, or a
// Buffer, TypedArray or DataView copied. Throws node's ERR_INVALID_ARG_TYPE
// for anything else, naming the argument `name`.
//
pub fn read_data(
    rt: *Runtime,
    state: Value,
    name: []const u8,
    value: Value,
    encoding: Value,
) Thrown!std.ArrayList(u8) {
    assert(name.len > 0);
    if (value_module.is_string(value)) {
        return string_in_encoding(rt, state, value, encoding);
    }
    if (value_module.is_object(value)) {
        const array_buffer = try node_shared.read_global(rt, "ArrayBuffer");
        const is_view = try call_method(rt, array_buffer, "isView", &.{value});
        if (conversions.to_boolean(is_view)) {
            const bytes = copy_view_bytes(rt, value).?;
            assert(bytes.items.len <= 0x7fff_ffff);
            return bytes;
        }
    }
    const expected = node_shared.make_array(rt);
    array_module.append(rt, expected, text(rt, "string"));
    array_module.append(rt, expected, text(rt, "Buffer"));
    array_module.append(rt, expected, text(rt, "TypedArray"));
    array_module.append(rt, expected, text(rt, "DataView"));
    return throw_invalid_arg_type(rt, state, name, expected, value);
}

//
// Returns the bytes a key argument holds: a string as utf8, a Buffer,
// TypedArray, DataView or ArrayBuffer copied, or a secret KeyObject's bytes.
// Throws node's ERR_INVALID_ARG_TYPE for anything else.
//
pub fn read_key_bytes(
    rt: *Runtime,
    state: Value,
    name: []const u8,
    value: Value,
) Thrown!std.ArrayList(u8) {
    assert(name.len > 0);
    if (value_module.is_string(value)) {
        return text_bytes(rt, value);
    }
    if (try key_object_bytes(rt, state, value)) |bytes| {
        return bytes;
    }
    if (copy_view_bytes(rt, value)) |bytes| {
        return bytes;
    }
    const expected = node_shared.make_array(rt);
    array_module.append(rt, expected, text(rt, "string"));
    array_module.append(rt, expected, text(rt, "ArrayBuffer"));
    array_module.append(rt, expected, text(rt, "Buffer"));
    array_module.append(rt, expected, text(rt, "TypedArray"));
    array_module.append(rt, expected, text(rt, "DataView"));
    array_module.append(rt, expected, text(rt, "KeyObject"));
    array_module.append(rt, expected, text(rt, "CryptoKey"));
    return throw_invalid_arg_type(rt, state, name, expected, value);
}

//
// Returns `bytes` in the encoding `encoding` names: a Buffer for no encoding
// or the buffer encoding, and the string Buffer gives for the bytes
// otherwise, with an unknown encoding giving the Buffer, as node's digest
// does.
//
pub fn bytes_in_encoding(
    rt: *Runtime,
    state: Value,
    bytes: []const u8,
    encoding: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    const made = try buffer_from_bytes(rt, state, bytes);
    if (!value_module.is_string(encoding)) {
        return made;
    }
    if (string.equals_latin1(rt, encoding, "buffer")) {
        return made;
    }
    const words = call_method(rt, made, "toString", &.{encoding}) catch {
        _ = promise.take_exception(rt);
        return made;
    };
    assert(value_module.is_string(words));
    return words;
}

//
// Fills `buffer` with random bytes from the platform layer, in the chunks
// the platform layer takes.
//
pub fn fill_random(rt: *Runtime, buffer: []u8) void {
    assert(rt.platform.os == .linux or rt.platform.os == .macos or
        rt.platform.os == .windows);
    var rest = buffer;
    while (rest.len > 0) {
        const count = @min(rest.len, 256);
        platform_module.fill_random(&rt.platform, rest[0..count]);
        rest = rest[count..];
    }
    assert(buffer.len <= 0x7fff_ffff);
}

//
// The random byte source the core's random_int_below draws from, held in a
// module-level slot the caller sets before drawing, because the core takes a
// plain function. The runtime is single-threaded, so one slot serves every
// draw.
//
pub var random_source_runtime: ?*Runtime = null;

//
// Fills `buffer` with random bytes for the core, through the runtime the
// caller recorded in random_source_runtime.
//
pub fn fill_random_for_core(buffer: []u8) void {
    const rt = random_source_runtime.?;
    assert(buffer.len <= 8);
    fill_random(rt, buffer);
}

//
// Returns a random integer below `range`, drawn from the platform layer
// without bias.
//
pub fn random_below(rt: *Runtime, range: u64) u64 {
    assert(range >= 1);
    assert(range <= 281474976710655);
    random_source_runtime = rt;
    const made = core.random_int_below(range, fill_random_for_core);
    random_source_runtime = null;
    assert(made < range);
    return made;
}

//
// Makes a UUID string from random bytes: version 4, or version 7 with the
// current time in milliseconds when `version` is 7.
//
pub fn make_uuid(rt: *Runtime, version: u32) Value {
    assert(version == 4 or version == 7);
    var bytes = [_]u8{0} ** 16;
    fill_random(rt, &bytes);
    var out = [_]u8{0} ** 36;
    if (version == 7) {
        const now = platform_module.wall_clock_nanoseconds(&rt.platform);
        core.format_uuid_v7(now / 1_000_000, &bytes, &out);
    } else {
        core.format_uuid(&bytes, &out);
    }
    const made = string.string_from_latin1(rt, &out);
    assert(string.length_of(made) == 36);
    return made;
}

//
// Queues task record `task` to run on the immediate queue, so a callback
// happens after the current turn, as node's crypto work does. The task's
// action field names what run_task does.
//
pub fn queue_task(rt: *Runtime, state: Value, task: Value) Thrown!void {
    assert(value_module.is_object(state));
    assert(value_module.is_object(task));
    set_field(rt, task, "state", state);
    const run = make_closure(rt, run_task_body, "", 0, task);
    const set_immediate = node_shared.read_global(rt, "setImmediate") catch {
        _ = promise.take_exception(rt);
        const process = try node_shared.state_get(rt, state, "process");
        _ = try call_method(rt, process, "nextTick", &.{run});
        return;
    };
    _ = try call_value(rt, set_immediate, undefined_value, &.{run});
}

//
// Queues a call of `callback` with `arguments` on the immediate queue.
//
pub fn queue_callback(
    rt: *Runtime,
    state: Value,
    callback: Value,
    arguments: []const Value,
) Thrown!void {
    assert(value_module.is_object(state));
    assert(is_function(callback));
    const task = make_record(rt);
    set_field(rt, task, "action", text(rt, "callback"));
    set_field(rt, task, "callback", callback);
    const args = node_shared.make_array(rt);
    for (arguments) |arg| {
        _ = try node_shared.array_push(rt, args, arg);
    }
    set_field(rt, task, "args", args);
    try queue_task(rt, state, task);
}

//
// Runs a queued task: a plain callback call, or a key derivation whose
// result or error goes to its callback, as its action names.
//
pub fn run_task_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const task = held_of(call);
    const state = field(rt, task, "state");
    assert(value_module.is_object(state));
    if (field_is_text(rt, task, "action", "callback")) {
        const callback = field(rt, task, "callback");
        const args = field(rt, task, "args");
        const count = try node_shared.array_length(rt, args);
        var held: [4]Value = undefined;
        var index: u64 = 0;
        while (index < count and index < held.len) : (index += 1) {
            held[index] = try node_shared.array_at(rt, args, index);
        }
        assert(count <= held.len);
        _ = try call_value(rt, callback, undefined_value, held[0..@intCast(count)]);
        return undefined_value;
    }
    if (field_is_text(rt, task, "action", "prime_job")) {
        // A prime job calls back as node's CryptoJob does: undefined and the
        // result, or the error alone.
        const callback = field(rt, task, "callback");
        const result = crypto_prime.run_task(rt, task) catch {
            const thrown = promise.take_exception(rt);
            _ = try call_value(rt, callback, undefined_value, &.{thrown});
            return undefined_value;
        };
        _ = try call_value(rt, callback, undefined_value, &.{ undefined_value, result });
        return undefined_value;
    }
    assert(field_is_text(rt, task, "action", "derive"));
    const callback = field(rt, task, "callback");
    const result = run_derive_task(rt, state, task) catch {
        const thrown = promise.take_exception(rt);
        _ = try call_value(rt, callback, undefined_value, &.{thrown});
        return undefined_value;
    };
    _ = try call_value(rt, callback, undefined_value, &.{ null_value, result });
    return undefined_value;
}

//
// Runs the key derivation a queued task holds and returns its result, as the
// synchronous form gives it. The task holds the operation name and the
// already-validated arguments as fields.
//
pub fn run_derive_task(rt: *Runtime, state: Value, task: Value) Thrown!Value {
    assert(value_module.is_object(state));
    assert(value_module.is_object(task));
    if (field_is_text(rt, task, "op", "pbkdf2")) {
        return derive_pbkdf2(rt, state, task);
    }
    if (field_is_text(rt, task, "op", "scrypt")) {
        return derive_scrypt(rt, state, task);
    }
    if (field_is_text(rt, task, "op", "argon2")) {
        return crypto_argon2.run_task(rt, state, task);
    }
    assert(field_is_text(rt, task, "op", "hkdf"));
    return derive_hkdf(rt, state, task);
}

//
// Makes a native resource holding `held`, for a holder record to keep. The holder's owner gives
// it back with free_native when the operation ends, and the collector gives it back when a
// program drops the holder without finishing, as native-resource.zig explains.
//
pub fn alloc_native(rt: *Runtime, comptime T: type, held: T) Value {
    const made = native_resource.create(rt, T, held);
    assert(native_resource.is_native_resource(made));
    return made;
}

//
// Returns the native state value of type `T` a holder record keeps under
// `name`, which must not have been freed.
//
pub fn native_of(rt: *Runtime, comptime T: type, holder: Value, name: []const u8) *T {
    assert(name.len > 0);
    return native_resource.get(T, field(rt, holder, name)).?;
}

//
// Returns whether the holder record keeps native state under `name` that was not freed yet.
//
pub fn has_native(rt: *Runtime, comptime T: type, holder: Value, name: []const u8) bool {
    assert(name.len > 0);
    return native_resource.get(T, field(rt, holder, name)) != null;
}

//
// Gives back the native state value of type `T` a holder record keeps under
// `name`, so a second free does nothing.
//
pub fn free_native(rt: *Runtime, comptime T: type, holder: Value, name: []const u8) void {
    assert(name.len > 0);
    const resource = field(rt, holder, name);
    assert(resource == undefined_value or native_resource.is_native_resource(resource));
    native_resource.release(rt, resource);
    assert(!has_native(rt, T, holder, name));
}

//
// Returns the holder record an instance keeps in the WeakMap the shared
// state holds under `map_name`, or throws ERR_INVALID_THIS for `type_name`.
//
pub fn holder_of(
    rt: *Runtime,
    state: Value,
    map_name: []const u8,
    this: Value,
    type_name: []const u8,
) Thrown!Value {
    assert(map_name.len > 0);
    assert(type_name.len > 0);
    return node_shared.instance_state(rt, state, map_name, this, type_name);
}

//
// Returns the hash algorithm `value` names, throwing node's errors: a
// non-string gives ERR_INVALID_ARG_TYPE, and a name jsn does not implement
// gives the plain Error node gives for createHash, or the coded TypeError
// `invalid_code` names when the caller passes one, as createHmac does.
//
pub fn read_algorithm(
    rt: *Runtime,
    state: Value,
    value: Value,
    invalid_code: []const u8,
) Thrown!core.HashAlgorithm {
    assert(value_module.is_object(state));
    if (!value_module.is_string(value)) {
        return throw_invalid_arg_type(rt, state, "algorithm", text(rt, "string"), value);
    }
    var name = text_bytes(rt, value);
    defer name.deinit(runtime_state.system_allocator(rt));
    if (core.hash_algorithm_from_name(name.items)) |algorithm| {
        return algorithm;
    }
    if (invalid_code.len == 0) {
        return throw_coded_error(rt, "Error", "", "Digest method not supported");
    }
    var message: errors.MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    errors.append_text(rt, &message, "Invalid digest: ");
    errors.append_text(rt, &message, name.items);
    const made = try make_coded_error(rt, "TypeError", invalid_code, "Invalid digest");
    try set_property(rt, made, "message", message_value(rt, &message));
    return runtime_state.throw_value(rt, made);
}

//
// The output length, or undefined where it is not given, once it is checked as node checks it: a
// number from 0 to 4294967295. `name` is what the errors call it.
//
pub fn read_output_length(rt: *Runtime, state: Value, given: Value, name: []const u8) Thrown!?u32 {
    assert(value_module.is_object(state));
    if (given == undefined_value) {
        return null;
    }
    if (!value_module.is_number(given)) {
        return throw_invalid_arg_type(rt, state, name, text(rt, "number"), given);
    }
    const number = value_module.to_number_unchecked(given);
    if (number != @floor(number)) {
        return throw_out_of_range(rt, state, name, "an integer", given);
    }
    if (number < 0 or number > 4294967295) {
        return throw_out_of_range(rt, state, name, ">= 0 && <= 4294967295", given);
    }
    return @intFromFloat(number);
}

//
// The output length of a new Hash: the one given, or the algorithm's own. Only a shake algorithm
// takes another than its own, as Hash::HashInit has it.
//
pub fn hash_output_length(rt: *Runtime, algorithm: core.HashAlgorithm, given: ?u32) Thrown!u32 {
    const own = core.hash_digest_length(algorithm);
    const length = given orelse return own;
    if (length != own and algorithm != .shake128 and algorithm != .shake256) {
        const message = "error:030000B2:digital envelope routines::not XOF or invalid length";
        const made = try make_coded_error(rt, "Error", "", message);
        try set_property(rt, made, "library", text(rt, "digital envelope routines"));
        try set_property(rt, made, "reason", text(rt, "not XOF or invalid length"));
        try set_property(rt, made, "code", text(rt, "ERR_OSSL_EVP_NOT_XOF_OR_INVALID_LENGTH"));
        return runtime_state.throw_value(rt, made);
    }
    return length;
}

//
// normalizeCShakeParameter for the options functionName and customization: throws node's errors
// for a value that is not text or bytes, or that holds a zero byte. Returns whether the option is
// given. The OpenSSL that node is built with has no cSHAKE, so a hash with either option can't be
// made, whatever the algorithm.
//
fn check_cshake_parameter(rt: *Runtime, state: Value, options: Value, name: []const u8) Thrown!bool {
    var value = try optional_property(rt, options, name);
    if (value == undefined_value) {
        return false;
    }
    var full_name: [32]u8 = undefined;
    const shown = std.fmt.bufPrint(&full_name, "options.{s}", .{name}) catch unreachable;
    if (value_module.is_string(value)) {
        value = try call_method(rt, try buffer_constructor(rt, state), "from", &.{value});
    }
    var bytes = copy_view_bytes(rt, value) orelse {
        const expected = node_shared.make_array(rt);
        for ([_][]const u8{ "string", "ArrayBuffer", "Buffer", "TypedArray", "DataView" }) |kind| {
            array_module.append(rt, expected, text(rt, kind));
        }
        return throw_invalid_arg_type(rt, state, shown, expected, value);
    };
    defer bytes.deinit(runtime_state.system_allocator(rt));
    if (std.mem.indexOfScalar(u8, bytes.items, 0) != null) {
        const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_VALUE");
        const reason = text(rt, "must not contain NUL bytes");
        return node_shared.throw_node_error(rt, constructor, &.{ text(rt, shown), value, reason });
    }
    return true;
}

//
// Returns the integer a size argument gives, truncating toward zero as node
// does, throwing node's errors for a non-number or an out-of-range value.
// `name` names the argument and `maximum` bounds it above; zero bounds below.
//
pub fn read_size(
    rt: *Runtime,
    state: Value,
    name: []const u8,
    value: Value,
    maximum: f64,
) Thrown!u64 {
    assert(name.len > 0);
    assert(maximum >= 0);
    if (!value_module.is_number(value)) {
        return throw_invalid_arg_type(rt, state, name, text(rt, "number"), value);
    }
    const number = value_module.to_number_unchecked(value);
    if (!(number >= 0) or number > maximum) {
        var range: errors.MessageText = .empty;
        defer range.deinit(runtime_state.system_allocator(rt));
        errors.append_text(rt, &range, ">= 0 && <= ");
        var digits: [32]u8 = undefined;
        const written = std.fmt.bufPrint(&digits, "{d}", .{@as(u64, @intFromFloat(maximum))});
        errors.append_text(rt, &range, written catch unreachable);
        const range_value = message_value(rt, &range);
        const constructor = try node_shared.state_get(rt, state, "ERR_OUT_OF_RANGE");
        return node_shared.throw_node_error(
            rt,
            constructor,
            &.{ text(rt, name), range_value, value },
        );
    }
    assert(number >= 0);
    return @intFromFloat(@floor(number));
}

//
// Returns the callback at argument `index`, or undefined when there is none,
// throwing node's error when the value there is not a function and the
// caller requires one or one was given.
//
pub fn read_callback(
    rt: *Runtime,
    state: Value,
    value: Value,
    required: bool,
) Thrown!Value {
    assert(value_module.is_object(state));
    if (is_function(value)) {
        return value;
    }
    if (!required and value == undefined_value) {
        return undefined_value;
    }
    return throw_invalid_arg_type(rt, state, "callback", text(rt, "function"), value);
}

//
// Makes a Hash or Hmac instance: a Transform stream whose _transform feeds
// the native state and whose _flush pushes the digest, with the class
// prototype of `class_name` and node's _options property. The holder record
// keeps the native state address, the algorithm and the output length.
//
pub fn make_hash_stream(
    rt: *Runtime,
    state: Value,
    class_name: []const u8,
    holder: Value,
    options: Value,
) Thrown!Value {
    assert(class_name.len > 0);
    assert(value_module.is_object(holder));
    set_field(rt, holder, "state", state);
    const stream_options = object.create_plain_object(rt);
    const transform = make_closure(rt, hash_transform_body, "transform", 3, holder);
    try set_property(rt, stream_options, "transform", transform);
    const flush = make_closure(rt, hash_flush_body, "flush", 1, holder);
    try set_property(rt, stream_options, "flush", flush);
    const transform_class = try node_shared.state_get(rt, state, "Transform");
    const stream = try function.construct(rt, transform_class, &.{stream_options}, transform_class);
    const constructor = try node_shared.state_get(rt, state, class_name);
    const prototype = try property(rt, constructor, "prototype");
    _ = object.set_prototype_of(rt, stream, prototype) catch {
        _ = promise.take_exception(rt);
    };
    var held_options = options;
    if (!value_module.is_object(held_options)) {
        held_options = object.create_plain_object(rt);
    }
    node_shared.define_data(rt, stream, "_options", held_options, attribute.default_data);
    const holders = try node_shared.state_get(rt, state, "hashHolders");
    _ = try node_shared.call_weak_map(rt, holders, "set", &.{ stream, holder });
    set_field(rt, holder, "stream", stream);
    assert(value_module.is_object(stream));
    return stream;
}

//
// Feeds a chunk written to a Hash or Hmac stream into its native state and
// calls the write callback, as node's _transform does.
//
pub fn hash_transform_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = held_of(call);
    const state = field(rt, holder, "state");
    const callback = argument(call, 2);
    var data = read_data(rt, state, "data", argument(call, 0), argument(call, 1)) catch {
        const thrown = promise.take_exception(rt);
        if (is_function(callback)) {
            _ = try call_value(rt, callback, call.this, &.{thrown});
        }
        return undefined_value;
    };
    defer data.deinit(runtime_state.system_allocator(rt));
    if (field_bool(rt, holder, "finalized")) {
        const made = try make_coded_error(
            rt,
            "Error",
            "ERR_CRYPTO_HASH_FINALIZED",
            "Digest already called",
        );
        if (is_function(callback)) {
            _ = try call_value(rt, callback, call.this, &.{made});
        }
        return undefined_value;
    }
    hash_feed(rt, holder, data.items);
    if (is_function(callback)) {
        _ = try call_value(rt, callback, call.this, &.{});
    }
    assert(value_module.is_object(state));
    return undefined_value;
}

//
// Pushes the digest of a Hash or Hmac stream and calls the flush callback,
// as node's _flush does, unless digest() already took it.
//
pub fn hash_flush_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = held_of(call);
    const state = field(rt, holder, "state");
    const callback = argument(call, 0);
    if (!field_bool(rt, holder, "finalized")) {
        const digest = try hash_take_digest(rt, state, holder);
        _ = try call_method(rt, call.this, "push", &.{digest});
    }
    if (is_function(callback)) {
        _ = try call_value(rt, callback, call.this, &.{});
    }
    assert(value_module.is_object(state));
    return undefined_value;
}

//
// Feeds `data` into the native state a hash holder keeps, hash or HMAC as
// its kind names.
//
pub fn hash_feed(rt: *Runtime, holder: Value, data: []const u8) void {
    assert(value_module.is_object(holder));
    assert(data.len <= 0x7fff_ffff);
    if (field_is_text(rt, holder, "kind", "hmac")) {
        const held = native_of(rt, core.Hmac, holder, "native");
        held.update(data);
        return;
    }
    assert(field_is_text(rt, holder, "kind", "hash"));
    const held = native_of(rt, core.Hasher, holder, "native");
    held.update(data);
}

//
// Takes the digest from a hash holder, marking it finalized and freeing the
// native state, and returns it as a Buffer of the holder's output length.
//
pub fn hash_take_digest(rt: *Runtime, state: Value, holder: Value) Thrown!Value {
    assert(value_module.is_object(state));
    assert(!field_bool(rt, holder, "finalized"));
    const output_length: usize = @intFromFloat(field_number(rt, holder, "outputLength"));
    const gpa = runtime_state.system_allocator(rt);
    const out = gpa.alloc(u8, output_length) catch out_of_memory(rt);
    defer gpa.free(out);
    if (field_is_text(rt, holder, "kind", "hmac")) {
        const held = native_of(rt, core.Hmac, holder, "native");
        held.final(out);
        free_native(rt, core.Hmac, holder, "native");
    } else {
        const held = native_of(rt, core.Hasher, holder, "native");
        held.final(out);
        free_native(rt, core.Hasher, holder, "native");
    }
    set_field_bool(rt, holder, "finalized", true);
    const made = try buffer_from_bytes(rt, state, out);
    assert(value_module.is_object(made));
    return made;
}

//
// Makes a Hash instance for the algorithm named with the options given, checking them in the
// order of node's Hash constructor.
//
pub fn make_hash(
    rt: *Runtime,
    state: Value,
    algorithm_value: Value,
    options: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    if (!value_module.is_string(algorithm_value)) {
        return throw_invalid_arg_type(rt, state, "algorithm", text(rt, "string"), algorithm_value);
    }
    var given: ?u32 = null;
    if (value_module.is_object(options)) {
        given = try read_output_length(rt, state, try optional_property(rt, options, "outputLength"), "options.outputLength");
    }
    const has_function_name = try check_cshake_parameter(rt, state, options, "functionName");
    const has_customization = try check_cshake_parameter(rt, state, options, "customization");
    const algorithm = try read_algorithm(rt, state, algorithm_value, "");
    if (has_function_name or has_customization) {
        return throw_coded_error(rt, "Error", "", "Digest method not supported");
    }
    const output_length = try hash_output_length(rt, algorithm, given);
    const holder = make_record(rt);
    set_field(rt, holder, "kind", text(rt, "hash"));
    set_field_number(rt, holder, "algorithm", @floatFromInt(@intFromEnum(algorithm)));
    set_field_number(rt, holder, "outputLength", @floatFromInt(output_length));
    const held = alloc_native(rt, core.Hasher, core.Hasher.init(algorithm));
    set_field(rt, holder, "native", held);
    const stream = try make_hash_stream(rt, state, "Hash", holder, options);
    assert(value_module.is_object(stream));
    return stream;
}

//
// Makes an Hmac instance for `algorithm` and `key` bytes.
//
pub fn make_hmac(
    rt: *Runtime,
    state: Value,
    algorithm: core.HashAlgorithm,
    key: []const u8,
    options: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    assert(algorithm != .shake128 and algorithm != .shake256);
    const holder = make_record(rt);
    set_field(rt, holder, "kind", text(rt, "hmac"));
    set_field_number(rt, holder, "algorithm", @floatFromInt(@intFromEnum(algorithm)));
    const digest_length = core.hash_digest_length(algorithm);
    set_field_number(rt, holder, "outputLength", @floatFromInt(digest_length));
    const held = alloc_native(rt, core.Hmac, core.Hmac.init(algorithm, key));
    set_field(rt, holder, "native", held);
    const stream = try make_hash_stream(rt, state, "Hmac", holder, options);
    assert(value_module.is_object(stream));
    return stream;
}

//
// crypto.createHash(algorithm, options): a Hash stream for the algorithm.
//
pub fn create_hash_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const made = try make_hash(rt, state, argument(call, 0), argument(call, 1));
    assert(value_module.is_object(made));
    return made;
}

//
// The Hash constructor, deprecated in node (DEP0179): the same instance
// createHash gives. The deprecation warning is not emitted.
//
pub fn hash_constructor_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const made = try make_hash(rt, state, argument(call, 0), argument(call, 1));
    assert(value_module.is_object(made));
    return made;
}

//
// crypto.createHmac(algorithm, key, options): an Hmac stream. A shake
// algorithm is refused as node refuses it.
//
pub fn create_hmac_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const algorithm = try read_algorithm(rt, state, argument(call, 0), "ERR_CRYPTO_INVALID_DIGEST");
    if (algorithm == .shake128 or algorithm == .shake256) {
        return throw_coded_error(
            rt,
            "TypeError",
            "ERR_CRYPTO_INVALID_DIGEST",
            "Invalid digest",
        );
    }
    var key = try read_key_bytes(rt, state, "key", argument(call, 1));
    defer key.deinit(runtime_state.system_allocator(rt));
    const made = try make_hmac(rt, state, algorithm, key.items, argument(call, 2));
    assert(value_module.is_object(made));
    return made;
}

//
// The Hmac constructor, deprecated in node (DEP0181): the same instance
// createHmac gives. The deprecation warning is not emitted.
//
pub fn hmac_constructor_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return create_hmac_body(rt, call);
}

//
// Hash.prototype.update and Hmac.prototype.update: feeds data and returns
// the stream, throwing ERR_CRYPTO_HASH_FINALIZED after digest.
//
pub fn hash_update_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const holder = try holder_of(rt, state, "hashHolders", call.this, "Hash");
    if (field_bool(rt, holder, "finalized")) {
        return throw_coded_error(
            rt,
            "Error",
            "ERR_CRYPTO_HASH_FINALIZED",
            "Digest already called",
        );
    }
    var data = try read_data(rt, state, "data", argument(call, 0), argument(call, 1));
    defer data.deinit(runtime_state.system_allocator(rt));
    hash_feed(rt, holder, data.items);
    assert(value_module.is_object(call.this));
    return call.this;
}

//
// Hash.prototype.digest: the digest in the encoding given, or a Buffer.
// A second call throws ERR_CRYPTO_HASH_FINALIZED.
//
pub fn hash_digest_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const holder = try holder_of(rt, state, "hashHolders", call.this, "Hash");
    if (field_bool(rt, holder, "finalized")) {
        return throw_coded_error(
            rt,
            "Error",
            "ERR_CRYPTO_HASH_FINALIZED",
            "Digest already called",
        );
    }
    const digest = try hash_take_digest(rt, state, holder);
    var bytes = copy_view_bytes(rt, digest).?;
    defer bytes.deinit(runtime_state.system_allocator(rt));
    const made = try bytes_in_encoding(rt, state, bytes.items, argument(call, 0));
    assert(made != undefined_value);
    return made;
}

//
// Hmac.prototype.digest: the digest in the encoding given, or a Buffer.
// A second call gives an empty Buffer, as node's does.
//
pub fn hmac_digest_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const holder = try holder_of(rt, state, "hashHolders", call.this, "Hmac");
    if (field_bool(rt, holder, "finalized")) {
        const made = try bytes_in_encoding(rt, state, &.{}, argument(call, 0));
        assert(made != undefined_value);
        return made;
    }
    const digest = try hash_take_digest(rt, state, holder);
    var bytes = copy_view_bytes(rt, digest).?;
    defer bytes.deinit(runtime_state.system_allocator(rt));
    const made = try bytes_in_encoding(rt, state, bytes.items, argument(call, 0));
    assert(made != undefined_value);
    return made;
}

//
// Hash.prototype.copy(options): a new Hash holding a copy of the state, so
// the two digests can diverge. After digest it throws as update does.
//
pub fn hash_copy_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const holder = try holder_of(rt, state, "hashHolders", call.this, "Hash");
    if (field_bool(rt, holder, "finalized")) {
        return throw_coded_error(
            rt,
            "Error",
            "ERR_CRYPTO_HASH_FINALIZED",
            "Digest already called",
        );
    }
    const algorithm: core.HashAlgorithm = @enumFromInt(
        @as(u8, @intFromFloat(field_number(rt, holder, "algorithm"))),
    );
    const options = argument(call, 0);
    var given: ?u32 = null;
    if (value_module.is_object(options)) {
        given = try read_output_length(rt, state, try optional_property(rt, options, "outputLength"), "options.outputLength");
    }
    // The copy's length is the algorithm's own unless its options give one, whatever this one's is.
    const output_length = try hash_output_length(rt, algorithm, given);
    const held = native_of(rt, core.Hasher, holder, "native");
    const copied = make_record(rt);
    set_field(rt, copied, "kind", text(rt, "hash"));
    set_field_number(rt, copied, "algorithm", @floatFromInt(@intFromEnum(algorithm)));
    set_field_number(rt, copied, "outputLength", @floatFromInt(output_length));
    set_field(rt, copied, "native", alloc_native(rt, core.Hasher, held.copy()));
    const stream = try make_hash_stream(rt, state, "Hash", copied, options);
    assert(value_module.is_object(stream));
    return stream;
}

//
// crypto.hash(algorithm, input, options): the one-shot digest, hex by default. `options` is the
// output encoding, or an object with outputEncoding, outputLength and the cSHAKE options.
//
pub fn hash_once_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const algorithm_value = argument(call, 0);
    if (!value_module.is_string(algorithm_value)) {
        return throw_invalid_arg_type(rt, state, "algorithm", text(rt, "string"), algorithm_value);
    }
    const gpa = runtime_state.system_allocator(rt);
    var data = try read_data(rt, state, "input", argument(call, 1), undefined_value);
    defer data.deinit(gpa);
    const options = argument(call, 2);
    var encoding = undefined_value;
    var given_length = undefined_value;
    var has_cshake_options = false;
    if (value_module.is_string(options)) {
        encoding = options;
    } else if (options != undefined_value) {
        const is_array = object.is_array(options);
        if (!value_module.is_object(options) or is_array or object.is_callable(options)) {
            return throw_invalid_arg_type(rt, state, "options", text(rt, "Object"), options);
        }
        given_length = try property(rt, options, "outputLength");
        encoding = try property(rt, options, "outputEncoding");
        const has_function_name = try check_cshake_parameter(rt, state, options, "functionName");
        const has_customization = try check_cshake_parameter(rt, state, options, "customization");
        has_cshake_options = has_function_name or has_customization;
    }
    if (value_module.is_nullish(encoding)) {
        encoding = text(rt, "hex");
    }
    if (!value_module.is_string(encoding)) {
        return throw_invalid_arg_type(rt, state, "outputEncoding", text(rt, "string"), encoding);
    }
    if (!is_known_encoding(rt, encoding)) {
        const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_VALUE");
        return node_shared.throw_node_error(rt, constructor, &.{ text(rt, "outputEncoding"), encoding });
    }
    const length = try read_output_length(rt, state, given_length, "outputLength");
    var name = text_bytes(rt, algorithm_value);
    defer name.deinit(gpa);
    const algorithm = core.hash_algorithm_from_name(name.items) orelse {
        return throw_hash_error(rt, "Digest method {s} is not supported", .{name.items});
    };
    const own_length = core.hash_digest_length(algorithm);
    const output_length = length orelse own_length;
    if (output_length != own_length and algorithm != .shake128 and algorithm != .shake256) {
        return throw_hash_error(
            rt,
            "Output length {d} is invalid for {s}, which does not support XOF",
            .{ output_length, name.items },
        );
    }
    if (has_cshake_options) {
        return throw_coded_error(rt, "Error", "", "Digest options are not supported");
    }
    const out = gpa.alloc(u8, output_length) catch out_of_memory(rt);
    defer gpa.free(out);
    core.hash_once(algorithm, data.items, out);
    const made = try bytes_in_encoding(rt, state, out, encoding);
    assert(made != undefined_value);
    return made;
}

//
// Throws the plain Error of a failed one-shot hash with the message `format` gives.
//
fn throw_hash_error(rt: *Runtime, comptime format: []const u8, arguments: anytype) Thrown {
    const gpa = runtime_state.system_allocator(rt);
    const message = std.fmt.allocPrint(gpa, format, arguments) catch out_of_memory(rt);
    defer gpa.free(message);
    return throw_coded_error(rt, "Error", "", message);
}

//
// Returns whether `encoding` names an encoding Buffer knows, including the
// buffer encoding crypto.hash takes.
//
pub fn is_known_encoding(rt: *Runtime, encoding: Value) bool {
    assert(value_module.is_string(encoding));
    const names = [_][]const u8{
        "utf8", "utf-8", "ucs2", "ucs-2", "utf16le", "utf-16le", "latin1",
        "binary", "ascii", "base64", "base64url", "hex", "buffer",
    };
    for (names) |name| {
        if (string.equals_latin1(rt, encoding, name)) {
            return true;
        }
    }
    return false;
}

//
// One cipher jsn implements: its node name, the core mode, the key length
// and the initial vector length it takes, and the mode name and NID
// getCipherInfo gives. An initial vector length of zero means any length
// the core accepts, as AES-GCM takes.
//
pub const CipherInfo = struct {
    //
    // The cipher's name as node lists it, such as aes-256-gcm.
    //
    name: []const u8,

    //
    // The core mode the cipher runs.
    //
    mode: core.CipherMode,

    //
    // The key length in bytes.
    //
    key_length: u32,

    //
    // The initial vector length in bytes, or zero for any the core accepts.
    //
    iv_length: u32,

    //
    // The mode name getCipherInfo gives, such as cbc, gcm or stream.
    //
    mode_name: []const u8,

    //
    // The OpenSSL NID getCipherInfo gives.
    //
    nid: u32,

    //
    // The block size getCipherInfo gives, absent for stream ciphers.
    //
    block_size: u32,
};

//
// The ciphers jsn implements, in getCiphers order for the names it lists.
// The other names node lists (aria, camellia, des, sm4, the AES wrap, SIV,
// OCB, XTS and CTS forms) throw ERR_NOT_IMPLEMENTED, as docs/crypto.md
// records.
//
pub const cipher_infos = [_]CipherInfo{
    .{
        .name = "aes-128-cbc",
        .mode = .cbc,
        .key_length = 16,
        .iv_length = 16,
        .mode_name = "cbc",
        .nid = 419,
        .block_size = 16,
    },
    .{
        .name = "aes-128-ccm",
        .mode = .ccm,
        .key_length = 16,
        .iv_length = 12,
        .mode_name = "ccm",
        .nid = 896,
        .block_size = 1,
    },
    .{
        .name = "aes-128-cfb",
        .mode = .cfb,
        .key_length = 16,
        .iv_length = 16,
        .mode_name = "cfb",
        .nid = 421,
        .block_size = 1,
    },
    .{
        .name = "aes-128-cfb1",
        .mode = .cfb1,
        .key_length = 16,
        .iv_length = 16,
        .mode_name = "cfb",
        .nid = 650,
        .block_size = 1,
    },
    .{
        .name = "aes-128-cfb8",
        .mode = .cfb8,
        .key_length = 16,
        .iv_length = 16,
        .mode_name = "cfb",
        .nid = 653,
        .block_size = 1,
    },
    .{
        .name = "aes-128-ctr",
        .mode = .ctr,
        .key_length = 16,
        .iv_length = 16,
        .mode_name = "ctr",
        .nid = 904,
        .block_size = 1,
    },
    .{
        .name = "aes-128-ecb",
        .mode = .ecb,
        .key_length = 16,
        .iv_length = 0,
        .mode_name = "ecb",
        .nid = 418,
        .block_size = 16,
    },
    .{
        .name = "aes-128-gcm",
        .mode = .gcm,
        .key_length = 16,
        .iv_length = 12,
        .mode_name = "gcm",
        .nid = 895,
        .block_size = 1,
    },
    .{
        .name = "aes-128-ofb",
        .mode = .ofb,
        .key_length = 16,
        .iv_length = 16,
        .mode_name = "ofb",
        .nid = 420,
        .block_size = 1,
    },
    .{
        .name = "aes-192-cbc",
        .mode = .cbc,
        .key_length = 24,
        .iv_length = 16,
        .mode_name = "cbc",
        .nid = 423,
        .block_size = 16,
    },
    .{
        .name = "aes-192-ccm",
        .mode = .ccm,
        .key_length = 24,
        .iv_length = 12,
        .mode_name = "ccm",
        .nid = 899,
        .block_size = 1,
    },
    .{
        .name = "aes-192-cfb",
        .mode = .cfb,
        .key_length = 24,
        .iv_length = 16,
        .mode_name = "cfb",
        .nid = 425,
        .block_size = 1,
    },
    .{
        .name = "aes-192-cfb1",
        .mode = .cfb1,
        .key_length = 24,
        .iv_length = 16,
        .mode_name = "cfb",
        .nid = 651,
        .block_size = 1,
    },
    .{
        .name = "aes-192-cfb8",
        .mode = .cfb8,
        .key_length = 24,
        .iv_length = 16,
        .mode_name = "cfb",
        .nid = 654,
        .block_size = 1,
    },
    .{
        .name = "aes-192-ctr",
        .mode = .ctr,
        .key_length = 24,
        .iv_length = 16,
        .mode_name = "ctr",
        .nid = 905,
        .block_size = 1,
    },
    .{
        .name = "aes-192-ecb",
        .mode = .ecb,
        .key_length = 24,
        .iv_length = 0,
        .mode_name = "ecb",
        .nid = 422,
        .block_size = 16,
    },
    .{
        .name = "aes-192-gcm",
        .mode = .gcm,
        .key_length = 24,
        .iv_length = 12,
        .mode_name = "gcm",
        .nid = 898,
        .block_size = 1,
    },
    .{
        .name = "aes-192-ofb",
        .mode = .ofb,
        .key_length = 24,
        .iv_length = 16,
        .mode_name = "ofb",
        .nid = 424,
        .block_size = 1,
    },
    .{
        .name = "aes-256-cbc",
        .mode = .cbc,
        .key_length = 32,
        .iv_length = 16,
        .mode_name = "cbc",
        .nid = 427,
        .block_size = 16,
    },
    .{
        .name = "aes-256-ccm",
        .mode = .ccm,
        .key_length = 32,
        .iv_length = 12,
        .mode_name = "ccm",
        .nid = 902,
        .block_size = 1,
    },
    .{
        .name = "aes-256-cfb",
        .mode = .cfb,
        .key_length = 32,
        .iv_length = 16,
        .mode_name = "cfb",
        .nid = 429,
        .block_size = 1,
    },
    .{
        .name = "aes-256-cfb1",
        .mode = .cfb1,
        .key_length = 32,
        .iv_length = 16,
        .mode_name = "cfb",
        .nid = 652,
        .block_size = 1,
    },
    .{
        .name = "aes-256-cfb8",
        .mode = .cfb8,
        .key_length = 32,
        .iv_length = 16,
        .mode_name = "cfb",
        .nid = 655,
        .block_size = 1,
    },
    .{
        .name = "aes-256-ctr",
        .mode = .ctr,
        .key_length = 32,
        .iv_length = 16,
        .mode_name = "ctr",
        .nid = 906,
        .block_size = 1,
    },
    .{
        .name = "aes-256-ecb",
        .mode = .ecb,
        .key_length = 32,
        .iv_length = 0,
        .mode_name = "ecb",
        .nid = 426,
        .block_size = 16,
    },
    .{
        .name = "aes-256-gcm",
        .mode = .gcm,
        .key_length = 32,
        .iv_length = 12,
        .mode_name = "gcm",
        .nid = 901,
        .block_size = 1,
    },
    .{
        .name = "aes-256-ofb",
        .mode = .ofb,
        .key_length = 32,
        .iv_length = 16,
        .mode_name = "ofb",
        .nid = 428,
        .block_size = 1,
    },
    .{
        .name = "aes128",
        .mode = .cbc,
        .key_length = 16,
        .iv_length = 16,
        .mode_name = "cbc",
        .nid = 419,
        .block_size = 16,
    },
    .{
        .name = "aes192",
        .mode = .cbc,
        .key_length = 24,
        .iv_length = 16,
        .mode_name = "cbc",
        .nid = 423,
        .block_size = 16,
    },
    .{
        .name = "aes256",
        .mode = .cbc,
        .key_length = 32,
        .iv_length = 16,
        .mode_name = "cbc",
        .nid = 427,
        .block_size = 16,
    },
    .{
        .name = "chacha20",
        .mode = .chacha20,
        .key_length = 32,
        .iv_length = 16,
        .mode_name = "stream",
        .nid = 1019,
        .block_size = 0,
    },
    .{
        .name = "chacha20-poly1305",
        .mode = .chacha20_poly1305,
        .key_length = 32,
        .iv_length = 12,
        .mode_name = "stream",
        .nid = 1018,
        .block_size = 0,
    },
};

//
// Returns the cipher info for `name`, case-insensitively, or null when jsn
// does not implement a cipher of that name.
//
pub fn cipher_info_from_name(name: []const u8) ?*const CipherInfo {
    assert(name.len <= 64);
    for (&cipher_infos) |*info| {
        if (std.ascii.eqlIgnoreCase(name, info.name)) {
            return info;
        }
    }
    return null;
}

//
// Returns whether `name` is a cipher node lists that jsn does not implement
// yet, so the caller can throw ERR_NOT_IMPLEMENTED rather than unknown
// cipher.
//
pub fn cipher_name_is_unimplemented(name: []const u8) bool {
    assert(name.len <= 64);
    for (cipher_names) |listed| {
        if (std.ascii.eqlIgnoreCase(name, listed)) {
            return cipher_info_from_name(name) == null;
        }
    }
    return false;
}

//
// Makes a Cipheriv or Decipheriv instance: a Transform stream whose
// _transform runs the cipher and whose _flush finishes it, with the class
// prototype of `class_name` and node's _decoder and _options properties.
//
pub fn make_cipher_stream(
    rt: *Runtime,
    state: Value,
    class_name: []const u8,
    holder: Value,
    options: Value,
) Thrown!Value {
    assert(class_name.len > 0);
    assert(value_module.is_object(holder));
    set_field(rt, holder, "state", state);
    const stream_options = object.create_plain_object(rt);
    const transform = make_closure(rt, cipher_transform_body, "transform", 3, holder);
    try set_property(rt, stream_options, "transform", transform);
    const flush = make_closure(rt, cipher_flush_body, "flush", 1, holder);
    try set_property(rt, stream_options, "flush", flush);
    const transform_class = try node_shared.state_get(rt, state, "Transform");
    const stream = try function.construct(rt, transform_class, &.{stream_options}, transform_class);
    const constructor = try node_shared.state_get(rt, state, class_name);
    const prototype = try property(rt, constructor, "prototype");
    _ = object.set_prototype_of(rt, stream, prototype) catch {
        _ = promise.take_exception(rt);
    };
    node_shared.define_data(rt, stream, "_decoder", null_value, attribute.default_data);
    var held_options = options;
    if (!value_module.is_object(held_options)) {
        held_options = object.create_plain_object(rt);
    }
    node_shared.define_data(rt, stream, "_options", held_options, attribute.default_data);
    const holders = try node_shared.state_get(rt, state, "cipherHolders");
    _ = try node_shared.call_weak_map(rt, holders, "set", &.{ stream, holder });
    set_field(rt, holder, "stream", stream);
    assert(value_module.is_object(stream));
    return stream;
}

//
// Runs a chunk written to a cipher stream through the cipher, pushes the
// output and calls the write callback, as node's _transform does.
//
pub fn cipher_transform_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = held_of(call);
    const state = field(rt, holder, "state");
    const callback = argument(call, 2);
    var data = read_data(rt, state, "data", argument(call, 0), argument(call, 1)) catch {
        const thrown = promise.take_exception(rt);
        if (is_function(callback)) {
            _ = try call_value(rt, callback, call.this, &.{thrown});
        }
        return undefined_value;
    };
    defer data.deinit(runtime_state.system_allocator(rt));
    const out = cipher_run_update(rt, holder, data.items) catch {
        const thrown = promise.take_exception(rt);
        if (is_function(callback)) {
            _ = try call_value(rt, callback, call.this, &.{thrown});
        }
        return undefined_value;
    };
    defer runtime_state.system_allocator(rt).free(out);
    if (out.len > 0) {
        const made = try buffer_from_bytes(rt, state, out);
        _ = try call_method(rt, call.this, "push", &.{made});
    }
    if (is_function(callback)) {
        _ = try call_value(rt, callback, call.this, &.{});
    }
    assert(value_module.is_object(state));
    return undefined_value;
}

//
// Finishes a cipher stream, pushes the last output and calls the flush
// callback, or calls it with the error final gave.
//
pub fn cipher_flush_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const holder = held_of(call);
    const state = field(rt, holder, "state");
    const callback = argument(call, 0);
    if (!field_bool(rt, holder, "finalized")) {
        const out = cipher_run_final(rt, holder) catch {
            const thrown = promise.take_exception(rt);
            if (is_function(callback)) {
                _ = try call_value(rt, callback, call.this, &.{thrown});
            }
            return undefined_value;
        };
        defer runtime_state.system_allocator(rt).free(out);
        if (out.len > 0) {
            const made = try buffer_from_bytes(rt, state, out);
            _ = try call_method(rt, call.this, "push", &.{made});
        }
    }
    if (is_function(callback)) {
        _ = try call_value(rt, callback, call.this, &.{});
    }
    assert(value_module.is_object(state));
    return undefined_value;
}

//
// Runs `data` through the cipher a holder keeps and returns the output in a
// slice the caller frees. After final it throws node's error.
//
pub fn cipher_run_update(rt: *Runtime, holder: Value, data: []const u8) Thrown![]u8 {
    assert(value_module.is_object(holder));
    if (field_bool(rt, holder, "finalized")) {
        return throw_coded_error(rt, "Error", "", "Trying to add data in unsupported state");
    }
    set_field_bool(rt, holder, "updated", true);
    const gpa = runtime_state.system_allocator(rt);
    const out = gpa.alloc(u8, data.len + 32) catch out_of_memory(rt);
    const held = native_of(rt, core.Cipher, holder, "native");
    const count = held.update(data, out);
    assert(count <= data.len + 32);
    // Shrunk to the bytes update wrote, so the caller frees the block it was given.
    return gpa.realloc(out, count) catch out_of_memory(rt);
}

//
// Finishes the cipher a holder keeps and returns the last output in a slice
// the caller frees, throwing node's errors for bad padding, a bad tag or a
// wrong final block length. The native state stays for getAuthTag, and the
// holder frees it when the tag is read or the stream ends.
//
pub fn cipher_run_final(rt: *Runtime, holder: Value) Thrown![]u8 {
    assert(value_module.is_object(holder));
    try check_ccm_tag_length(rt, holder);
    if (field_bool(rt, holder, "finalized")) {
        return throw_coded_error(rt, "Error", "ERR_CRYPTO_INVALID_STATE", "Invalid state");
    }
    set_field_bool(rt, holder, "finalized", true);
    const gpa = runtime_state.system_allocator(rt);
    const out = gpa.alloc(u8, 64) catch out_of_memory(rt);
    const held = native_of(rt, core.Cipher, holder, "native");
    const count = held.final(out) catch |err| {
        gpa.free(out);
        switch (err) {
            error.InvalidPadding => return throw_coded_error(
                rt,
                "Error",
                "ERR_OSSL_BAD_DECRYPT",
                "error:1C800064:Provider routines::bad decrypt",
            ),
            error.InvalidLength => return throw_coded_error(
                rt,
                "Error",
                "ERR_OSSL_WRONG_FINAL_BLOCK_LENGTH",
                "error:1C80006B:Provider routines::wrong final block length",
            ),
            error.AuthenticationFailed => return throw_coded_error(
                rt,
                "Error",
                "",
                "Unsupported state or unable to authenticate data",
            ),
            error.InvalidTagLength => return throw_coded_error(
                rt,
                "TypeError",
                "ERR_CRYPTO_INVALID_AUTH_TAG",
                "Invalid authentication tag length",
            ),
            error.OutOfMemory => out_of_memory(rt),
            else => return throw_coded_error(
                rt,
                "Error",
                "ERR_CRYPTO_INVALID_STATE",
                "Invalid state",
            ),
        }
    };
    assert(count <= 64);
    // Shrunk to the bytes final wrote, so the caller frees the block it was given.
    return gpa.realloc(out, count) catch out_of_memory(rt);
}

//
// Makes a cipher instance of the kind `encrypting` names from the arguments
// createCipheriv and the constructors take: algorithm, key, iv and options.
//
pub fn make_cipher(
    rt: *Runtime,
    state: Value,
    encrypting: bool,
    algorithm_value: Value,
    key_value: Value,
    iv_value: Value,
    options: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    if (!value_module.is_string(algorithm_value)) {
        return throw_invalid_arg_type(
            rt,
            state,
            "algorithm",
            text(rt, "string"),
            algorithm_value,
        );
    }
    var name = text_bytes(rt, algorithm_value);
    defer name.deinit(runtime_state.system_allocator(rt));
    const info = cipher_info_from_name(name.items) orelse {
        if (cipher_name_is_unimplemented(name.items)) {
            return throw_not_implemented(rt, name.items);
        }
        return throw_coded_error(rt, "Error", "ERR_CRYPTO_UNKNOWN_CIPHER", "Unknown cipher");
    };
    var key = try read_key_bytes(rt, state, "key", key_value);
    defer key.deinit(runtime_state.system_allocator(rt));
    if (key.items.len != info.key_length) {
        return throw_coded_error(
            rt,
            "RangeError",
            "ERR_CRYPTO_INVALID_KEYLEN",
            "Invalid key length",
        );
    }
    var iv: std.ArrayList(u8) = .empty;
    defer iv.deinit(runtime_state.system_allocator(rt));
    if (!value_module.is_nullish(iv_value)) {
        iv = try read_key_bytes(rt, state, "iv", iv_value);
    }
    const iv_ok = switch (info.mode) {
        .ecb => iv.items.len == 0,
        .gcm => iv.items.len >= 1 and iv.items.len <= 1024,
        .ccm => iv.items.len >= 7 and iv.items.len <= 13,
        else => iv.items.len == info.iv_length,
    };
    if (!iv_ok) {
        return throw_coded_error(
            rt,
            "TypeError",
            "ERR_CRYPTO_INVALID_IV",
            "Invalid initialization vector",
        );
    }
    var tag_length: u32 = 16;
    const given_tag_length = try optional_property(rt, options, "authTagLength");
    if (given_tag_length != undefined_value) {
        if (!value_module.is_number(given_tag_length)) {
            const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_VALUE");
            return node_shared.throw_node_error(
                rt,
                constructor,
                &.{ text(rt, "options.authTagLength"), given_tag_length },
            );
        }
        const number = value_module.to_number_unchecked(given_tag_length);
        if (number < 0 or number > 1024 or number != @floor(number) or
            !core.cipher_tag_length_is_valid(info.mode, @intFromFloat(number)))
        {
            var message: errors.MessageText = .empty;
            defer message.deinit(runtime_state.system_allocator(rt));
            errors.append_text(rt, &message, "Invalid authentication tag length: ");
            var digits: [32]u8 = undefined;
            const written = std.fmt.bufPrint(&digits, "{d}", .{number});
            errors.append_text(rt, &message, written catch unreachable);
            const made = try make_coded_error(
                rt,
                "TypeError",
                "ERR_CRYPTO_INVALID_AUTH_TAG",
                "Invalid authentication tag length",
            );
            try set_property(rt, made, "message", message_value(rt, &message));
            return runtime_state.throw_value(rt, made);
        }
        tag_length = @intFromFloat(number);
    }
    const gpa = runtime_state.system_allocator(rt);
    const cipher = if (encrypting)
        core.Cipher.init_encrypt(info.mode, key.items, iv.items, gpa)
    else
        core.Cipher.init_decrypt(info.mode, key.items, iv.items, gpa);
    var made_cipher = cipher catch {
        return throw_coded_error(rt, "Error", "ERR_CRYPTO_UNKNOWN_CIPHER", "Unknown cipher");
    };
    made_cipher.tag_length = tag_length;
    const holder = make_record(rt);
    set_field_bool(rt, holder, "encrypting", encrypting);
    set_field_number(rt, holder, "mode", @floatFromInt(@intFromEnum(info.mode)));
    set_field_number(rt, holder, "authTagLength", @floatFromInt(tag_length));
    set_field_bool(rt, holder, "authTagLengthGiven", given_tag_length != undefined_value);
    set_field(rt, holder, "cipherName", text(rt, info.name));
    set_field(rt, holder, "native", alloc_native(rt, core.Cipher, made_cipher));
    var class_name: []const u8 = "Decipheriv";
    if (encrypting) {
        class_name = "Cipheriv";
    }
    const stream = try make_cipher_stream(rt, state, class_name, holder, options);
    assert(value_module.is_object(stream));
    return stream;
}

//
// crypto.createCipheriv(algorithm, key, iv, options): a Cipheriv stream.
//
pub fn create_cipheriv_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const made = try make_cipher(
        rt,
        state,
        true,
        argument(call, 0),
        argument(call, 1),
        argument(call, 2),
        argument(call, 3),
    );
    assert(value_module.is_object(made));
    return made;
}

//
// crypto.createDecipheriv(algorithm, key, iv, options): a Decipheriv
// stream.
//
pub fn create_decipheriv_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const made = try make_cipher(
        rt,
        state,
        false,
        argument(call, 0),
        argument(call, 1),
        argument(call, 2),
        argument(call, 3),
    );
    assert(value_module.is_object(made));
    return made;
}

//
// Cipheriv.prototype.update and Decipheriv.prototype.update: runs data
// through the cipher and gives the output in the encoding named, a Buffer by
// default. A string data argument takes an input encoding before the output
// encoding; other data takes the output encoding alone.
//
pub fn cipher_update_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const holder = try holder_of(rt, state, "cipherHolders", call.this, "Cipheriv");
    const data_value = argument(call, 0);
    var input_encoding = undefined_value;
    var output_encoding = argument(call, 1);
    if (value_module.is_string(data_value)) {
        input_encoding = argument(call, 1);
        output_encoding = argument(call, 2);
    }
    var data = try read_data(rt, state, "data", data_value, input_encoding);
    defer data.deinit(runtime_state.system_allocator(rt));
    const out = try cipher_run_update(rt, holder, data.items);
    defer runtime_state.system_allocator(rt).free(out);
    const made = try bytes_in_encoding(rt, state, out, output_encoding);
    assert(made != undefined_value);
    return made;
}

//
// Cipheriv.prototype.final and Decipheriv.prototype.final: the last output
// in the encoding named, a Buffer by default.
//
pub fn cipher_final_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const holder = try holder_of(rt, state, "cipherHolders", call.this, "Cipheriv");
    const out = try cipher_run_final(rt, holder);
    defer runtime_state.system_allocator(rt).free(out);
    const made = try bytes_in_encoding(rt, state, out, argument(call, 0));
    assert(made != undefined_value);
    return made;
}

//
// Cipheriv.prototype.setAutoPadding and Decipheriv.prototype.setAutoPadding:
// turns PKCS#7 padding on or off for the block modes and returns the stream.
// No argument means true, as node's does.
//
pub fn cipher_set_auto_padding_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const holder = try holder_of(rt, state, "cipherHolders", call.this, "Cipheriv");
    var enabled = true;
    if (argument(call, 0) != undefined_value) {
        enabled = conversions.to_boolean(argument(call, 0));
    }
    const held = native_of(rt, core.Cipher, holder, "native");
    held.set_auto_padding(enabled);
    assert(value_module.is_object(call.this));
    return call.this;
}

//
// Cipheriv.prototype.getAuthTag: the authentication tag after final, as a
// Buffer of the authTagLength. Before final, or for a mode with no tag, it
// throws node's error.
//
pub fn cipher_get_auth_tag_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const holder = try holder_of(rt, state, "cipherHolders", call.this, "Cipheriv");
    const mode: core.CipherMode = @enumFromInt(
        @as(u8, @intFromFloat(field_number(rt, holder, "mode"))),
    );
    if (!core.cipher_mode_is_aead(mode) or !field_bool(rt, holder, "finalized")) {
        return throw_coded_error(
            rt,
            "Error",
            "ERR_CRYPTO_INVALID_STATE",
            "Invalid state for operation getAuthTag",
        );
    }
    const held = native_of(rt, core.Cipher, holder, "native");
    const tag = held.auth_tag();
    const tag_length: usize = @intFromFloat(field_number(rt, holder, "authTagLength"));
    assert(tag_length <= 16);
    const made = try buffer_from_bytes(rt, state, tag[0..tag_length]);
    assert(value_module.is_object(made));
    return made;
}

//
// Decipheriv.prototype.setAuthTag: records the tag final checks, whose
// length must match the authTagLength option, and returns the stream.
//
pub fn cipher_set_auth_tag_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const holder = try holder_of(rt, state, "cipherHolders", call.this, "Decipheriv");
    var tag = try read_data(rt, state, "tag", argument(call, 0), undefined_value);
    defer tag.deinit(runtime_state.system_allocator(rt));
    const expected: usize = @intFromFloat(field_number(rt, holder, "authTagLength"));
    if (tag.items.len != expected) {
        var message: errors.MessageText = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        errors.append_text(rt, &message, "Invalid authentication tag length: ");
        var digits: [32]u8 = undefined;
        const written = std.fmt.bufPrint(&digits, "{d}", .{tag.items.len});
        errors.append_text(rt, &message, written catch unreachable);
        const made = try make_coded_error(
            rt,
            "TypeError",
            "ERR_CRYPTO_INVALID_AUTH_TAG",
            "Invalid authentication tag length",
        );
        try set_property(rt, made, "message", message_value(rt, &message));
        return runtime_state.throw_value(rt, made);
    }
    const held = native_of(rt, core.Cipher, holder, "native");
    held.set_auth_tag(tag.items);
    assert(value_module.is_object(call.this));
    return call.this;
}

//
// Throws node's error when a CCM cipher was made without authTagLength,
// which node requires before setAAD and final.
//
pub fn check_ccm_tag_length(rt: *Runtime, holder: Value) Thrown!void {
    assert(value_module.is_object(holder));
    const mode: core.CipherMode = @enumFromInt(
        @as(u8, @intFromFloat(field_number(rt, holder, "mode"))),
    );
    if (mode != .ccm or field_bool(rt, holder, "authTagLengthGiven")) {
        return;
    }
    var message: errors.MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    errors.append_text(rt, &message, "authTagLength required for ");
    errors.append_string(rt, &message, field(rt, holder, "cipherName"));
    const made = try make_coded_error(
        rt,
        "TypeError",
        "ERR_CRYPTO_INVALID_AUTH_TAG",
        "authTagLength required",
    );
    try set_property(rt, made, "message", message_value(rt, &message));
    return runtime_state.throw_value(rt, made);
}

//
// Cipheriv.prototype.setAAD and Decipheriv.prototype.setAAD: feeds the
// associated data before any update and returns the stream. CCM needs the
// plaintextLength option, as node requires.
//
pub fn cipher_set_aad_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const holder = try holder_of(rt, state, "cipherHolders", call.this, "Cipheriv");
    const mode: core.CipherMode = @enumFromInt(
        @as(u8, @intFromFloat(field_number(rt, holder, "mode"))),
    );
    if (!core.cipher_mode_is_aead(mode) or field_bool(rt, holder, "updated") or
        field_bool(rt, holder, "finalized"))
    {
        return throw_coded_error(
            rt,
            "Error",
            "ERR_CRYPTO_INVALID_STATE",
            "Invalid state for operation setAAD",
        );
    }
    try check_ccm_tag_length(rt, holder);
    var data = try read_data(rt, state, "buffer", argument(call, 0), undefined_value);
    defer data.deinit(runtime_state.system_allocator(rt));
    const held = native_of(rt, core.Cipher, holder, "native");
    if (mode == .ccm) {
        const given = try optional_property(rt, argument(call, 1), "plaintextLength");
        if (!value_module.is_number(given)) {
            return throw_coded_error(
                rt,
                "TypeError",
                "ERR_MISSING_ARGS",
                "options.plaintextLength required for CCM mode with AAD",
            );
        }
        const length = value_module.to_number_unchecked(given);
        assert(length >= 0);
        held.set_plaintext_length(@intFromFloat(length));
    }
    held.set_aad(data.items);
    assert(value_module.is_object(call.this));
    return call.this;
}

//
// crypto.randomBytes(size, callback): a Buffer of random bytes, or the
// callback form giving it after the current turn. Validation throws
// synchronously, as node's does.
//
pub fn random_bytes_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const size = try read_size(rt, state, "size", argument(call, 0), 2147483647);
    const callback = try read_callback(rt, state, argument(call, 1), false);
    const gpa = runtime_state.system_allocator(rt);
    const bytes = gpa.alloc(u8, size) catch out_of_memory(rt);
    defer gpa.free(bytes);
    fill_random(rt, bytes);
    const made = try buffer_from_bytes(rt, state, bytes);
    if (callback != undefined_value) {
        try queue_callback(rt, state, callback, &.{ null_value, made });
        return undefined_value;
    }
    assert(value_module.is_object(made));
    return made;
}

//
// Reads the buffer, offset and size randomFill takes, validating as node
// does, and returns the byte range to fill as an offset and count. The
// buffer's bytes are the live view, so filling them fills the program's
// buffer.
//
pub fn read_fill_range(
    rt: *Runtime,
    state: Value,
    buffer_value: Value,
    offset_value: Value,
    size_value: Value,
) Thrown!struct { bytes: []u8, offset: u64, count: u64 } {
    assert(value_module.is_object(state));
    if (!value_module.is_object(buffer_value)) {
        const expected = node_shared.make_array(rt);
        array_module.append(rt, expected, text(rt, "ArrayBuffer"));
        array_module.append(rt, expected, text(rt, "ArrayBufferView"));
        return throw_invalid_arg_type(rt, state, "buf", expected, buffer_value);
    }
    const bytes = node_buffer.bytes_argument(rt, buffer_value) catch {
        _ = promise.take_exception(rt);
        const expected = node_shared.make_array(rt);
        array_module.append(rt, expected, text(rt, "ArrayBuffer"));
        array_module.append(rt, expected, text(rt, "ArrayBufferView"));
        return throw_invalid_arg_type(rt, state, "buf", expected, buffer_value);
    };
    var offset: u64 = 0;
    if (offset_value != undefined_value) {
        offset = try read_size(rt, state, "offset", offset_value, @floatFromInt(bytes.len));
    }
    var count: u64 = bytes.len - offset;
    if (size_value != undefined_value) {
        count = try read_size(rt, state, "size", size_value, 2147483647);
        if (offset + count > bytes.len) {
            var bound: [40]u8 = undefined;
            const bound_text = std.fmt.bufPrint(&bound, "<= {d}", .{bytes.len});
            return throw_out_of_range(
                rt,
                state,
                "size + offset",
                bound_text catch unreachable,
                value_module.from_number(@floatFromInt(offset + count)),
            );
        }
    }
    assert(offset + count <= bytes.len);
    return .{ .bytes = bytes, .offset = offset, .count = count };
}

//
// crypto.randomFillSync(buf, offset, size): fills the buffer range with
// random bytes and returns the buffer.
//
pub fn random_fill_sync_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const range = try read_fill_range(
        rt,
        state,
        argument(call, 0),
        argument(call, 1),
        argument(call, 2),
    );
    fill_random(rt, range.bytes[@intCast(range.offset)..][0..@intCast(range.count)]);
    assert(value_module.is_object(argument(call, 0)));
    return argument(call, 0);
}

//
// crypto.randomFill(buf, offset, size, callback): fills the buffer range
// and calls back with it after the current turn. The callback may follow
// the buffer directly, or the offset, as node's argument forms allow.
//
pub fn random_fill_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    var offset_value = argument(call, 1);
    var size_value = argument(call, 2);
    var callback = argument(call, 3);
    if (is_function(offset_value)) {
        callback = offset_value;
        offset_value = undefined_value;
        size_value = undefined_value;
    } else if (is_function(size_value)) {
        callback = size_value;
        size_value = undefined_value;
    }
    callback = try read_callback(rt, state, callback, true);
    const range = try read_fill_range(rt, state, argument(call, 0), offset_value, size_value);
    fill_random(rt, range.bytes[@intCast(range.offset)..][0..@intCast(range.count)]);
    try queue_callback(rt, state, callback, &.{ null_value, argument(call, 0) });
    return undefined_value;
}

//
// Returns the safe integer an argument gives, throwing node's error naming
// `name` when it is not one.
//
pub fn read_safe_integer(
    rt: *Runtime,
    state: Value,
    name: []const u8,
    value: Value,
) Thrown!i64 {
    assert(name.len > 0);
    if (!value_module.is_number(value)) {
        return throw_invalid_arg_type(rt, state, name, text(rt, "a safe integer"), value);
    }
    const number = value_module.to_number_unchecked(value);
    if (number != @floor(number) or number < -9007199254740991 or
        number > 9007199254740991)
    {
        return throw_invalid_arg_type(rt, state, name, text(rt, "a safe integer"), value);
    }
    assert(number >= -9007199254740991);
    return @intFromFloat(number);
}

//
// crypto.randomInt(min, max, callback): a random integer in [min, max), or
// [0, max) with one argument, with the callback form giving it after the
// current turn. Validation throws synchronously, as node's does.
//
pub fn random_int_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    var minimum: i64 = 0;
    var maximum: i64 = 0;
    var callback = argument(call, 2);
    if (argument(call, 1) == undefined_value or is_function(argument(call, 1))) {
        maximum = try read_safe_integer(rt, state, "max", argument(call, 0));
        callback = argument(call, 1);
    } else {
        minimum = try read_safe_integer(rt, state, "min", argument(call, 0));
        maximum = try read_safe_integer(rt, state, "max", argument(call, 1));
    }
    callback = try read_callback(rt, state, callback, false);
    if (maximum <= minimum) {
        var range: errors.MessageText = .empty;
        defer range.deinit(runtime_state.system_allocator(rt));
        errors.append_text(rt, &range, "greater than the value of \"min\" (");
        var digits: [32]u8 = undefined;
        const written = std.fmt.bufPrint(&digits, "{d}", .{minimum});
        errors.append_text(rt, &range, written catch unreachable);
        errors.append_text(rt, &range, ")");
        const constructor = try node_shared.state_get(rt, state, "ERR_OUT_OF_RANGE");
        return node_shared.throw_node_error(
            rt,
            constructor,
            &.{
                text(rt, "max"),
                message_value(rt, &range),
                value_module.from_number(@floatFromInt(maximum)),
            },
        );
    }
    const span: u64 = @intCast(maximum - minimum);
    if (span > 281474976710655) {
        return throw_out_of_range(
            rt,
            state,
            "max - min",
            "<= 281474976710655",
            value_module.from_number(@floatFromInt(span)),
        );
    }
    const made = value_module.from_number(@floatFromInt(minimum + @as(i64, @intCast(
        random_below(rt, span),
    ))));
    if (callback != undefined_value) {
        try queue_callback(rt, state, callback, &.{ null_value, made });
        return undefined_value;
    }
    assert(value_module.is_number(made));
    return made;
}

//
// crypto.randomUUID(options): a version 4 UUID string. The
// disableEntropyCache option is validated as node validates it; jsn holds
// no entropy cache, so it changes nothing.
//
pub fn random_uuid_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const given = try optional_property(rt, argument(call, 0), "disableEntropyCache");
    if (given != undefined_value and !value_module.is_boolean(given)) {
        return throw_invalid_arg_type(
            rt,
            state,
            "options.disableEntropyCache",
            text(rt, "boolean"),
            given,
        );
    }
    const made = make_uuid(rt, 4);
    assert(value_module.is_string(made));
    return made;
}

//
// crypto.randomUUIDv7(options): a version 7 UUID string, with the current
// time in its first fields.
//
pub fn random_uuid_v7_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const given = try optional_property(rt, argument(call, 0), "disableEntropyCache");
    if (given != undefined_value and !value_module.is_boolean(given)) {
        return throw_invalid_arg_type(
            rt,
            state,
            "options.disableEntropyCache",
            text(rt, "boolean"),
            given,
        );
    }
    const made = make_uuid(rt, 7);
    assert(value_module.is_string(made));
    return made;
}

//
// crypto.timingSafeEqual(buf1, buf2): whether the two buffers hold the same
// bytes, compared without leaking where they differ. Buffers of different
// lengths throw node's error.
//
pub fn timing_safe_equal_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    var first = try read_timing_argument(rt, state, "buf1", argument(call, 0));
    defer first.deinit(runtime_state.system_allocator(rt));
    var second = try read_timing_argument(rt, state, "buf2", argument(call, 1));
    defer second.deinit(runtime_state.system_allocator(rt));
    if (first.items.len != second.items.len) {
        return throw_coded_error(
            rt,
            "RangeError",
            "ERR_CRYPTO_TIMING_SAFE_EQUAL_LENGTH",
            "Input buffers must have the same byte length",
        );
    }
    if (core.timing_safe_equal(first.items, second.items)) {
        return true_value;
    }
    return false_value;
}

//
// Returns the bytes a timingSafeEqual argument holds, copied, throwing
// node's error without the received value, as node writes it there.
//
pub fn read_timing_argument(
    rt: *Runtime,
    state: Value,
    name: []const u8,
    value: Value,
) Thrown!std.ArrayList(u8) {
    assert(name.len > 0);
    assert(value_module.is_object(state));
    if (copy_view_bytes(rt, value)) |bytes| {
        return bytes;
    }
    var message: errors.MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    errors.append_text(rt, &message, "The \"");
    errors.append_text(rt, &message, name);
    errors.append_text(
        rt,
        &message,
        "\" argument must be an instance of ArrayBuffer, Buffer, TypedArray, or DataView.",
    );
    const made = try make_coded_error(rt, "TypeError", "ERR_INVALID_ARG_TYPE", "Invalid argument");
    try set_property(rt, made, "message", message_value(rt, &message));
    return runtime_state.throw_value(rt, made);
}

//
// Returns the bytes a buffer argument holds, copied, throwing node's
// ERR_INVALID_ARG_TYPE naming `name` when it is not an ArrayBuffer, Buffer,
// TypedArray or DataView.
//
pub fn read_view_argument(
    rt: *Runtime,
    state: Value,
    name: []const u8,
    value: Value,
) Thrown!std.ArrayList(u8) {
    assert(name.len > 0);
    if (copy_view_bytes(rt, value)) |bytes| {
        return bytes;
    }
    const expected = node_shared.make_array(rt);
    array_module.append(rt, expected, text(rt, "ArrayBuffer"));
    array_module.append(rt, expected, text(rt, "Buffer"));
    array_module.append(rt, expected, text(rt, "TypedArray"));
    array_module.append(rt, expected, text(rt, "DataView"));
    return throw_invalid_arg_type(rt, state, name, expected, value);
}

//
// Reads the arguments pbkdf2 and pbkdf2Sync take into a task record,
// validating as node does, so the synchronous and callback forms run the
// same derivation. The record holds the password and salt as Buffers.
//
pub fn read_pbkdf2_task(
    rt: *Runtime,
    state: Value,
    password_value: Value,
    salt_value: Value,
    iterations_value: Value,
    keylen_value: Value,
    digest_value: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    var password = try read_key_bytes(rt, state, "password", password_value);
    defer password.deinit(runtime_state.system_allocator(rt));
    var salt = try read_key_bytes(rt, state, "salt", salt_value);
    defer salt.deinit(runtime_state.system_allocator(rt));
    if (!value_module.is_number(iterations_value)) {
        return throw_invalid_arg_type(
            rt,
            state,
            "iterations",
            text(rt, "number"),
            iterations_value,
        );
    }
    const iterations = value_module.to_number_unchecked(iterations_value);
    if (!(iterations >= 1) or iterations > 2147483647) {
        return throw_out_of_range(
            rt,
            state,
            "iterations",
            ">= 1 && <= 2147483647",
            iterations_value,
        );
    }
    const keylen = try read_size(rt, state, "keylen", keylen_value, 2147483647);
    const algorithm = try read_algorithm(rt, state, digest_value, "ERR_CRYPTO_INVALID_DIGEST");
    if (algorithm == .shake128 or algorithm == .shake256) {
        return throw_coded_error(rt, "TypeError", "ERR_CRYPTO_INVALID_DIGEST", "Invalid digest");
    }
    const task = make_record(rt);
    set_field(rt, task, "op", text(rt, "pbkdf2"));
    set_field(rt, task, "password", try buffer_from_bytes(rt, state, password.items));
    set_field(rt, task, "salt", try buffer_from_bytes(rt, state, salt.items));
    set_field_number(rt, task, "iterations", @floor(iterations));
    set_field_number(rt, task, "keylen", @floatFromInt(keylen));
    set_field_number(rt, task, "algorithm", @floatFromInt(@intFromEnum(algorithm)));
    assert(value_module.is_object(task));
    return task;
}

//
// Runs the PBKDF2 derivation a task record holds and returns the key as a
// Buffer. A zero key length fails as node's does.
//
pub fn derive_pbkdf2(rt: *Runtime, state: Value, task: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const keylen: usize = @intFromFloat(field_number(rt, task, "keylen"));
    if (keylen == 0) {
        return throw_coded_error(rt, "Error", "", "PBKDF2 derivation failed");
    }
    var password = copy_view_bytes(rt, field(rt, task, "password")).?;
    defer password.deinit(runtime_state.system_allocator(rt));
    var salt = copy_view_bytes(rt, field(rt, task, "salt")).?;
    defer salt.deinit(runtime_state.system_allocator(rt));
    const algorithm: core.HashAlgorithm = @enumFromInt(
        @as(u8, @intFromFloat(field_number(rt, task, "algorithm"))),
    );
    const iterations: u32 = @intFromFloat(field_number(rt, task, "iterations"));
    const gpa = runtime_state.system_allocator(rt);
    const out = gpa.alloc(u8, keylen) catch out_of_memory(rt);
    defer gpa.free(out);
    core.pbkdf2(algorithm, password.items, salt.items, iterations, out);
    const made = try buffer_from_bytes(rt, state, out);
    assert(value_module.is_object(made));
    return made;
}

//
// crypto.pbkdf2Sync(password, salt, iterations, keylen, digest): the
// derived key as a Buffer.
//
pub fn pbkdf2_sync_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const task = try read_pbkdf2_task(
        rt,
        state,
        argument(call, 0),
        argument(call, 1),
        argument(call, 2),
        argument(call, 3),
        argument(call, 4),
    );
    const made = try derive_pbkdf2(rt, state, task);
    assert(value_module.is_object(made));
    return made;
}

//
// crypto.pbkdf2(password, salt, iterations, keylen, digest, callback): the
// derived key through the callback after the current turn. Validation
// throws synchronously, as node's does.
//
pub fn pbkdf2_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const callback = try read_callback(rt, state, argument(call, 5), true);
    const task = try read_pbkdf2_task(
        rt,
        state,
        argument(call, 0),
        argument(call, 1),
        argument(call, 2),
        argument(call, 3),
        argument(call, 4),
    );
    set_field(rt, task, "action", text(rt, "derive"));
    set_field(rt, task, "callback", callback);
    try queue_task(rt, state, task);
    return undefined_value;
}

//
// Reads the arguments scrypt and scryptSync take into a task record,
// validating the cost parameters and the memory bound as node does. The
// defaults are N 16384, r 8, p 1 and maxmem 32 MiB.
//
pub fn read_scrypt_task(
    rt: *Runtime,
    state: Value,
    password_value: Value,
    salt_value: Value,
    keylen_value: Value,
    options: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    var password = try read_key_bytes(rt, state, "password", password_value);
    defer password.deinit(runtime_state.system_allocator(rt));
    var salt = try read_key_bytes(rt, state, "salt", salt_value);
    defer salt.deinit(runtime_state.system_allocator(rt));
    const keylen = try read_size(rt, state, "keylen", keylen_value, 2147483647);
    var cost: f64 = 16384;
    var block_size: f64 = 8;
    var parallelization: f64 = 1;
    var maxmem: f64 = 32 * 1024 * 1024;
    if (value_module.is_object(options)) {
        cost = try read_scrypt_option(rt, state, options, "N", "cost", cost);
        block_size = try read_scrypt_option(rt, state, options, "r", "blockSize", block_size);
        parallelization = try read_scrypt_option(
            rt,
            state,
            options,
            "p",
            "parallelization",
            parallelization,
        );
        maxmem = try read_scrypt_option(rt, state, options, "maxmem", "maxmem", maxmem);
    }
    if (block_size == 0) {
        block_size = 8;
    }
    if (parallelization == 0) {
        parallelization = 1;
    }
    const cost_int: u64 = @intFromFloat(@max(cost, 0));
    const valid_cost = cost >= 2 and cost == @floor(cost) and
        (cost_int & (cost_int - 1)) == 0;
    const memory = 128 * cost * block_size + 128 * block_size * parallelization;
    if (!valid_cost or block_size < 1 or parallelization < 1 or memory > maxmem) {
        if (valid_cost and memory > maxmem) {
            return throw_coded_error(
                rt,
                "RangeError",
                "ERR_CRYPTO_INVALID_SCRYPT_PARAMS",
                "Invalid scrypt params: error:030000AC:digital envelope " ++
                    "routines::memory limit exceeded",
            );
        }
        return throw_coded_error(
            rt,
            "RangeError",
            "ERR_CRYPTO_INVALID_SCRYPT_PARAMS",
            "Invalid scrypt params",
        );
    }
    const task = make_record(rt);
    set_field(rt, task, "op", text(rt, "scrypt"));
    set_field(rt, task, "password", try buffer_from_bytes(rt, state, password.items));
    set_field(rt, task, "salt", try buffer_from_bytes(rt, state, salt.items));
    set_field_number(rt, task, "keylen", @floatFromInt(keylen));
    set_field_number(rt, task, "cost", cost);
    set_field_number(rt, task, "blockSize", block_size);
    set_field_number(rt, task, "parallelization", parallelization);
    assert(value_module.is_object(task));
    return task;
}

//
// Returns a scrypt option's value, reading `name` and then its alias
// `alias`, or `fallback` when neither is given. A non-number throws node's
// error naming the option.
//
pub fn read_scrypt_option(
    rt: *Runtime,
    state: Value,
    options: Value,
    name: []const u8,
    alias: []const u8,
    fallback: f64,
) Thrown!f64 {
    assert(name.len > 0);
    assert(alias.len > 0);
    var given = try optional_property(rt, options, name);
    if (given == undefined_value and !std.mem.eql(u8, name, alias)) {
        given = try optional_property(rt, options, alias);
    }
    if (given == undefined_value) {
        return fallback;
    }
    if (!value_module.is_number(given)) {
        return throw_invalid_arg_type(rt, state, name, text(rt, "number"), given);
    }
    const number = value_module.to_number_unchecked(given);
    assert(!std.math.isNan(number) or number != number);
    return number;
}

//
// Runs the scrypt derivation a task record holds and returns the key as a
// Buffer.
//
pub fn derive_scrypt(rt: *Runtime, state: Value, task: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const keylen: usize = @intFromFloat(field_number(rt, task, "keylen"));
    var password = copy_view_bytes(rt, field(rt, task, "password")).?;
    defer password.deinit(runtime_state.system_allocator(rt));
    var salt = copy_view_bytes(rt, field(rt, task, "salt")).?;
    defer salt.deinit(runtime_state.system_allocator(rt));
    const gpa = runtime_state.system_allocator(rt);
    const out = gpa.alloc(u8, keylen) catch out_of_memory(rt);
    defer gpa.free(out);
    core.scrypt(
        gpa,
        password.items,
        salt.items,
        @intFromFloat(field_number(rt, task, "cost")),
        @intFromFloat(field_number(rt, task, "blockSize")),
        @intFromFloat(field_number(rt, task, "parallelization")),
        out,
    ) catch {
        return throw_coded_error(
            rt,
            "RangeError",
            "ERR_CRYPTO_INVALID_SCRYPT_PARAMS",
            "Invalid scrypt params",
        );
    };
    const made = try buffer_from_bytes(rt, state, out);
    assert(value_module.is_object(made));
    return made;
}

//
// crypto.scryptSync(password, salt, keylen, options): the derived key as a
// Buffer.
//
pub fn scrypt_sync_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const task = try read_scrypt_task(
        rt,
        state,
        argument(call, 0),
        argument(call, 1),
        argument(call, 2),
        argument(call, 3),
    );
    const made = try derive_scrypt(rt, state, task);
    assert(value_module.is_object(made));
    return made;
}

//
// crypto.scrypt(password, salt, keylen, options, callback): the derived key
// through the callback after the current turn. The options may be left out.
// Validation throws synchronously, as node's does.
//
pub fn scrypt_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    var options = argument(call, 3);
    var callback = argument(call, 4);
    if (is_function(options)) {
        callback = options;
        options = undefined_value;
    }
    callback = try read_callback(rt, state, callback, true);
    const task = try read_scrypt_task(
        rt,
        state,
        argument(call, 0),
        argument(call, 1),
        argument(call, 2),
        options,
    );
    set_field(rt, task, "action", text(rt, "derive"));
    set_field(rt, task, "callback", callback);
    try queue_task(rt, state, task);
    return undefined_value;
}

//
// Reads the arguments hkdf and hkdfSync take into a task record, validating
// as node does. The record holds the input key material, salt and info as
// Buffers.
//
pub fn read_hkdf_task(
    rt: *Runtime,
    state: Value,
    digest_value: Value,
    ikm_value: Value,
    salt_value: Value,
    info_value: Value,
    length_value: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    const algorithm = try read_algorithm(rt, state, digest_value, "ERR_CRYPTO_INVALID_DIGEST");
    if (algorithm == .shake128 or algorithm == .shake256) {
        return throw_coded_error(rt, "TypeError", "ERR_CRYPTO_INVALID_DIGEST", "Invalid digest");
    }
    var ikm = try read_key_bytes(rt, state, "ikm", ikm_value);
    defer ikm.deinit(runtime_state.system_allocator(rt));
    var salt = try read_key_bytes(rt, state, "salt", salt_value);
    defer salt.deinit(runtime_state.system_allocator(rt));
    var info = try read_key_bytes(rt, state, "info", info_value);
    defer info.deinit(runtime_state.system_allocator(rt));
    const length = try read_size(rt, state, "length", length_value, 9007199254740991);
    if (length > 255 * core.hash_digest_length(algorithm)) {
        return throw_coded_error(
            rt,
            "RangeError",
            "ERR_CRYPTO_INVALID_KEYLEN",
            "Invalid key length",
        );
    }
    const task = make_record(rt);
    set_field(rt, task, "op", text(rt, "hkdf"));
    set_field(rt, task, "ikm", try buffer_from_bytes(rt, state, ikm.items));
    set_field(rt, task, "salt", try buffer_from_bytes(rt, state, salt.items));
    set_field(rt, task, "info", try buffer_from_bytes(rt, state, info.items));
    set_field_number(rt, task, "length", @floatFromInt(length));
    set_field_number(rt, task, "algorithm", @floatFromInt(@intFromEnum(algorithm)));
    assert(value_module.is_object(task));
    return task;
}

//
// Runs the HKDF derivation a task record holds and returns the key as an
// ArrayBuffer, as node's hkdf gives. A zero length fails as node's does.
//
pub fn derive_hkdf(rt: *Runtime, state: Value, task: Value) Thrown!Value {
    assert(value_module.is_object(state));
    const length: usize = @intFromFloat(field_number(rt, task, "length"));
    if (length == 0) {
        return throw_coded_error(rt, "Error", "", "HKDF derivation failed");
    }
    var ikm = copy_view_bytes(rt, field(rt, task, "ikm")).?;
    defer ikm.deinit(runtime_state.system_allocator(rt));
    var salt = copy_view_bytes(rt, field(rt, task, "salt")).?;
    defer salt.deinit(runtime_state.system_allocator(rt));
    var info = copy_view_bytes(rt, field(rt, task, "info")).?;
    defer info.deinit(runtime_state.system_allocator(rt));
    const algorithm: core.HashAlgorithm = @enumFromInt(
        @as(u8, @intFromFloat(field_number(rt, task, "algorithm"))),
    );
    const gpa = runtime_state.system_allocator(rt);
    const out = gpa.alloc(u8, length) catch out_of_memory(rt);
    defer gpa.free(out);
    core.hkdf(algorithm, ikm.items, salt.items, info.items, out);
    const made = try array_buffer_from_bytes(rt, out);
    assert(value_module.is_object(made));
    return made;
}

//
// crypto.hkdfSync(digest, ikm, salt, info, length): the derived key as an
// ArrayBuffer.
//
pub fn hkdf_sync_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const task = try read_hkdf_task(
        rt,
        state,
        argument(call, 0),
        argument(call, 1),
        argument(call, 2),
        argument(call, 3),
        argument(call, 4),
    );
    const made = try derive_hkdf(rt, state, task);
    assert(value_module.is_object(made));
    return made;
}

//
// crypto.hkdf(digest, ikm, salt, info, length, callback): the derived key
// through the callback after the current turn. Validation throws
// synchronously, as node's does.
//
pub fn hkdf_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const callback = try read_callback(rt, state, argument(call, 5), true);
    const task = try read_hkdf_task(
        rt,
        state,
        argument(call, 0),
        argument(call, 1),
        argument(call, 2),
        argument(call, 3),
        argument(call, 4),
    );
    set_field(rt, task, "action", text(rt, "derive"));
    set_field(rt, task, "callback", callback);
    try queue_task(rt, state, task);
    return undefined_value;
}
//
// The digest names getHashes gives, in the order node gives them. The
// names jsn does not implement (sm3, the keccak forms, md5-sha1) throw
// when used, as docs/crypto.md records.
//
pub const hash_names = [_][]const u8{
    "RSA-MD5", "RSA-RIPEMD160", "RSA-SHA1", "RSA-SHA1-2", "RSA-SHA224", "RSA-SHA256",
    "RSA-SHA3-224", "RSA-SHA3-256", "RSA-SHA3-384", "RSA-SHA3-512", "RSA-SHA384", "RSA-SHA512",
    "RSA-SHA512/224", "RSA-SHA512/256", "RSA-SM3", "blake2b-512", "blake2b512", "blake2s-256",
    "blake2s256", "id-rsassa-pkcs1-v1_5-with-sha3-224", "id-rsassa-pkcs1-v1_5-with-sha3-256",
    "id-rsassa-pkcs1-v1_5-with-sha3-384", "id-rsassa-pkcs1-v1_5-with-sha3-512", "keccak-224",
    "keccak-256", "keccak-384", "keccak-512", "keccak-kmac-128", "keccak-kmac-256",
    "keccak-kmac128", "keccak-kmac256", "md5", "md5-sha1", "md5WithRSAEncryption", "ripemd",
    "ripemd-160", "ripemd160", "ripemd160WithRSA", "rmd160", "sha-1", "sha-224", "sha-256",
    "sha-256/192", "sha-384", "sha-512", "sha-512/224", "sha-512/256", "sha1",
    "sha1WithRSAEncryption", "sha2-224", "sha2-256", "sha2-256/192", "sha2-384", "sha2-512",
    "sha2-512/224", "sha2-512/256", "sha224", "sha224WithRSAEncryption", "sha256", "sha256-192",
    "sha256WithRSAEncryption", "sha3-224", "sha3-256", "sha3-384", "sha3-512", "sha384",
    "sha384WithRSAEncryption", "sha512", "sha512-224", "sha512-224WithRSAEncryption",
    "sha512-256", "sha512-256WithRSAEncryption", "sha512WithRSAEncryption", "shake-128",
    "shake-256", "shake128", "shake256", "sm3", "sm3WithRSAEncryption", "ssl3-md5", "ssl3-sha1",
};

//
// The cipher names getCiphers gives, in the order node gives them. Only
// the AES and ChaCha20 forms in cipher_infos are implemented; the rest
// throw ERR_NOT_IMPLEMENTED when used.
//
pub const cipher_names = [_][]const u8{
    "aes-128-cbc", "aes-128-cbc-cts", "aes-128-ccm", "aes-128-cfb", "aes-128-cfb1",
    "aes-128-cfb8", "aes-128-ctr", "aes-128-ecb", "aes-128-gcm", "aes-128-gcm-siv", "aes-128-ocb",
    "aes-128-ofb", "aes-128-siv", "aes-128-wrap", "aes-128-wrap-inv", "aes-128-wrap-pad",
    "aes-128-wrap-pad-inv", "aes-128-xts", "aes-192-cbc", "aes-192-cbc-cts", "aes-192-ccm",
    "aes-192-cfb", "aes-192-cfb1", "aes-192-cfb8", "aes-192-ctr", "aes-192-ecb", "aes-192-gcm",
    "aes-192-gcm-siv", "aes-192-ocb", "aes-192-ofb", "aes-192-siv", "aes-192-wrap",
    "aes-192-wrap-inv", "aes-192-wrap-pad", "aes-192-wrap-pad-inv", "aes-256-cbc",
    "aes-256-cbc-cts", "aes-256-ccm", "aes-256-cfb", "aes-256-cfb1", "aes-256-cfb8",
    "aes-256-ctr", "aes-256-ecb", "aes-256-gcm", "aes-256-gcm-siv", "aes-256-ocb", "aes-256-ofb",
    "aes-256-siv", "aes-256-wrap", "aes-256-wrap-inv", "aes-256-wrap-pad", "aes-256-wrap-pad-inv",
    "aes-256-xts", "aes128", "aes128-wrap", "aes128-wrap-inv", "aes128-wrap-pad",
    "aes128-wrap-pad-inv", "aes192", "aes192-wrap", "aes192-wrap-inv", "aes192-wrap-pad",
    "aes192-wrap-pad-inv", "aes256", "aes256-wrap", "aes256-wrap-inv", "aes256-wrap-pad",
    "aes256-wrap-pad-inv", "aria-128-cbc", "aria-128-ccm", "aria-128-cfb", "aria-128-cfb1",
    "aria-128-cfb8", "aria-128-ctr", "aria-128-ecb", "aria-128-gcm", "aria-128-ofb",
    "aria-192-cbc", "aria-192-ccm", "aria-192-cfb", "aria-192-cfb1", "aria-192-cfb8",
    "aria-192-ctr", "aria-192-ecb", "aria-192-gcm", "aria-192-ofb", "aria-256-cbc",
    "aria-256-ccm", "aria-256-cfb", "aria-256-cfb1", "aria-256-cfb8", "aria-256-ctr",
    "aria-256-ecb", "aria-256-gcm", "aria-256-ofb", "aria128", "aria192", "aria256",
    "camellia-128-cbc", "camellia-128-cbc-cts", "camellia-128-cfb", "camellia-128-cfb1",
    "camellia-128-cfb8", "camellia-128-ctr", "camellia-128-ecb", "camellia-128-ofb",
    "camellia-192-cbc", "camellia-192-cbc-cts", "camellia-192-cfb", "camellia-192-cfb1",
    "camellia-192-cfb8", "camellia-192-ctr", "camellia-192-ecb", "camellia-192-ofb",
    "camellia-256-cbc", "camellia-256-cbc-cts", "camellia-256-cfb", "camellia-256-cfb1",
    "camellia-256-cfb8", "camellia-256-ctr", "camellia-256-ecb", "camellia-256-ofb",
    "camellia128", "camellia192", "camellia256", "chacha20", "chacha20-poly1305", "des-ede",
    "des-ede-cbc", "des-ede-cfb", "des-ede-ecb", "des-ede-ofb", "des-ede3", "des-ede3-cbc",
    "des-ede3-cfb", "des-ede3-cfb1", "des-ede3-cfb8", "des-ede3-ecb", "des-ede3-ofb", "des3",
    "des3-wrap", "id-aes128-ccm", "id-aes128-gcm", "id-aes128-wrap", "id-aes128-wrap-pad",
    "id-aes192-ccm", "id-aes192-gcm", "id-aes192-wrap", "id-aes192-wrap-pad", "id-aes256-ccm",
    "id-aes256-gcm", "id-aes256-wrap", "id-aes256-wrap-pad", "id-smime-alg-cms3deswrap", "sm4",
    "sm4-cbc", "sm4-ccm", "sm4-cfb", "sm4-cfb128", "sm4-ctr", "sm4-ecb", "sm4-gcm", "sm4-ofb",
    "sm4-ofb128", "sm4-xts",
};

//
// The curve names getCurves gives, in the order node gives them: the curves
// node-crypto-ec-curves.zig holds, which ECDH works on.
//
pub const curve_names = blk: {
    var names: [ec_curves.curves.len][]const u8 = undefined;
    for (&names, ec_curves.curves) |*name, curve| name.* = curve.name;
    break :blk names;
};

//
// The MAC names getMacs gives, in the order node gives them. createMac
// is not implemented yet.
//
pub const mac_names = [_][]const u8{
    "blake2bmac", "blake2smac", "cmac", "gmac", "hmac", "kmac-128", "kmac-256", "kmac128",
    "kmac256", "poly1305", "siphash",
};

//
// Makes an array of strings from `names`, as getHashes and its relatives
// give a fresh array on every call.
//
pub fn text_array(rt: *Runtime, names: []const []const u8) Value {
    assert(names.len > 0);
    const made = node_shared.make_array(rt);
    for (names) |name| {
        array_module.append(rt, made, text(rt, name));
    }
    assert(node_shared.array_length(rt, made) catch unreachable == names.len);
    return made;
}

//
// crypto.getHashes(): the digest names node lists.
//
pub fn get_hashes_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = state_of(call);
    const made = text_array(rt, &hash_names);
    assert(value_module.is_object(made));
    return made;
}

//
// crypto.getCiphers(): the cipher names node lists.
//
pub fn get_ciphers_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = state_of(call);
    const made = text_array(rt, &cipher_names);
    assert(value_module.is_object(made));
    return made;
}

//
// crypto.getCurves(): the curve names node lists.
//
pub fn get_curves_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = state_of(call);
    const made = text_array(rt, &curve_names);
    assert(value_module.is_object(made));
    return made;
}

//
// crypto.getMacs(): the MAC names node lists.
//
pub fn get_macs_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = state_of(call);
    const made = text_array(rt, &mac_names);
    assert(value_module.is_object(made));
    return made;
}

//
// crypto.getCipherInfo(nameOrNid, options): the mode, name, NID, key length,
// block size and initial vector length of a cipher jsn implements, as a
// null-prototype object, or undefined for a name it does not know. The
// keyLength and ivLength options node takes for variable-length ciphers are
// read and left unused, since every implemented cipher has fixed lengths.
//
pub fn get_cipher_info_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const given = argument(call, 0);
    var found: ?*const CipherInfo = null;
    if (value_module.is_string(given)) {
        var name = text_bytes(rt, given);
        defer name.deinit(runtime_state.system_allocator(rt));
        found = cipher_info_from_name(name.items);
    } else if (value_module.is_number(given)) {
        const nid = value_module.to_number_unchecked(given);
        for (&cipher_infos) |*info| {
            if (@as(f64, @floatFromInt(info.nid)) == nid) {
                found = info;
                break;
            }
        }
    } else {
        const expected = node_shared.make_array(rt);
        array_module.append(rt, expected, text(rt, "string"));
        array_module.append(rt, expected, text(rt, "number"));
        return throw_invalid_arg_type(rt, state, "nameOrNid", expected, given);
    }
    const info = found orelse return undefined_value;
    const made = object.create_object(rt, null_value);
    node_shared.define_data(rt, made, "mode", text(rt, info.mode_name), attribute.default_data);
    var name: []const u8 = info.name;
    if (info.mode == .gcm) {
        name = switch (info.key_length) {
            16 => "id-aes128-gcm",
            24 => "id-aes192-gcm",
            else => "id-aes256-gcm",
        };
    }
    if (info.mode == .ccm) {
        name = switch (info.key_length) {
            16 => "id-aes128-ccm",
            24 => "id-aes192-ccm",
            else => "id-aes256-ccm",
        };
    }
    if (std.mem.eql(u8, name, "aes128")) {
        name = "aes-128-cbc";
    }
    if (std.mem.eql(u8, name, "aes192")) {
        name = "aes-192-cbc";
    }
    if (std.mem.eql(u8, name, "aes256")) {
        name = "aes-256-cbc";
    }
    node_shared.define_data(rt, made, "name", text(rt, name), attribute.default_data);
    node_shared.define_data(
        rt,
        made,
        "nid",
        value_module.from_number(@floatFromInt(info.nid)),
        attribute.default_data,
    );
    node_shared.define_data(
        rt,
        made,
        "keyLength",
        value_module.from_number(@floatFromInt(info.key_length)),
        attribute.default_data,
    );
    if (info.block_size > 0) {
        node_shared.define_data(
            rt,
            made,
            "blockSize",
            value_module.from_number(@floatFromInt(info.block_size)),
            attribute.default_data,
        );
    }
    if (info.mode != .ecb) {
        node_shared.define_data(
            rt,
            made,
            "ivLength",
            value_module.from_number(@floatFromInt(info.iv_length)),
            attribute.default_data,
        );
    }
    assert(value_module.is_object(made));
    return made;
}

//
// Makes a secret KeyObject holding `bytes`: an instance of the secret key
// class over KeyObject, with the bytes in its holder record and the brand
// symbol util.types.isKeyObject reads.
//
pub fn make_secret_key(rt: *Runtime, state: Value, bytes: []const u8) Thrown!Value {
    assert(value_module.is_object(state));
    const constructor = try node_shared.state_get(rt, state, "SecretKeyObject");
    const prototype = try property(rt, constructor, "prototype");
    const made = object.create_object(rt, prototype);
    const holder = make_record(rt);
    set_field(rt, holder, "state", state);
    set_field(rt, holder, "type", text(rt, "secret"));
    set_field(rt, holder, "bytes", try buffer_from_bytes(rt, state, bytes));
    const holders = try node_shared.state_get(rt, state, "keyHolders");
    _ = try node_shared.call_weak_map(rt, holders, "set", &.{ made, holder });
    try define_brand(rt, state, made, "keyObjectBrand");
    assert(value_module.is_object(made));
    return made;
}

//
// Defines the brand symbol the shared state holds under `brand_name` on
// `target` with the value true, not enumerable, so util.types can tell the
// values this module made from other objects.
//
pub fn define_brand(rt: *Runtime, state: Value, target: Value, brand_name: []const u8) Thrown!void {
    assert(brand_name.len > 0);
    assert(value_module.is_object(target));
    const brand = try node_shared.state_get(rt, state, brand_name);
    const descriptor = object.data_descriptor(true_value, attribute.configurable);
    object.define_property_or_throw(rt, target, brand, &descriptor) catch {
        _ = promise.take_exception(rt);
    };
}

//
// Returns the holder record of a KeyObject, or null when `value` is not one
// this module made.
//
pub fn key_holder_of(rt: *Runtime, state: Value, value: Value) Thrown!?Value {
    assert(value_module.is_object(state));
    if (!value_module.is_object(value)) {
        return null;
    }
    const holders = try node_shared.state_get(rt, state, "keyHolders");
    const held = try node_shared.call_weak_map(rt, holders, "get", &.{value});
    if (held == undefined_value) {
        return null;
    }
    assert(value_module.is_object(held));
    return held;
}

//
// Returns a copy of the bytes a secret KeyObject holds, or null when `value`
// is not a secret KeyObject.
//
pub fn key_object_bytes(
    rt: *Runtime,
    state: Value,
    value: Value,
) Thrown!?std.ArrayList(u8) {
    assert(value_module.is_object(state));
    const holder = (try key_holder_of(rt, state, value)) orelse return null;
    if (!field_is_text(rt, holder, "type", "secret")) {
        return null;
    }
    const bytes = copy_view_bytes(rt, field(rt, holder, "bytes")).?;
    assert(bytes.items.len <= 0x7fff_ffff);
    return bytes;
}

//
// crypto.createSecretKey(key, encoding): a secret KeyObject from bytes, or
// from a string in the encoding named, utf8 by default.
//
pub fn create_secret_key_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const given = argument(call, 0);
    var bytes: std.ArrayList(u8) = undefined;
    if (value_module.is_string(given)) {
        const encoding = argument(call, 1);
        if (value_module.is_string(encoding) and !is_known_encoding(rt, encoding)) {
            var message: errors.MessageText = .empty;
            defer message.deinit(runtime_state.system_allocator(rt));
            errors.append_text(rt, &message, "Unknown encoding: ");
            var name = text_bytes(rt, encoding);
            defer name.deinit(runtime_state.system_allocator(rt));
            errors.append_text(rt, &message, name.items);
            const made = try make_coded_error(
                rt,
                "TypeError",
                "ERR_UNKNOWN_ENCODING",
                "Unknown encoding",
            );
            try set_property(rt, made, "message", message_value(rt, &message));
            return runtime_state.throw_value(rt, made);
        }
        bytes = try string_in_encoding(rt, state, given, encoding);
    } else if (copy_view_bytes(rt, given)) |held| {
        bytes = held;
    } else {
        const expected = node_shared.make_array(rt);
        array_module.append(rt, expected, text(rt, "ArrayBuffer"));
        array_module.append(rt, expected, text(rt, "Buffer"));
        array_module.append(rt, expected, text(rt, "TypedArray"));
        array_module.append(rt, expected, text(rt, "DataView"));
        return throw_invalid_arg_type(rt, state, "key", expected, given);
    }
    defer bytes.deinit(runtime_state.system_allocator(rt));
    const made = try make_secret_key(rt, state, bytes.items);
    assert(value_module.is_object(made));
    return made;
}

//
// KeyObject.prototype.type: secret, public or private, from the holder.
//
pub fn key_type_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const holder = try holder_of(rt, state, "keyHolders", call.this, "KeyObject");
    const made = field(rt, holder, "type");
    assert(value_module.is_string(made));
    return made;
}

//
// SecretKeyObject.prototype.symmetricKeySize: the byte length of the key.
//
pub fn key_symmetric_size_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const holder = try holder_of(rt, state, "keyHolders", call.this, "KeyObject");
    var bytes = copy_view_bytes(rt, field(rt, holder, "bytes")).?;
    defer bytes.deinit(runtime_state.system_allocator(rt));
    const made = value_module.from_number(@floatFromInt(bytes.items.len));
    assert(value_module.is_number(made));
    return made;
}

//
// SecretKeyObject.prototype.export(options): the key bytes as a Buffer, or
// as a JWK object for the jwk format.
//
pub fn key_export_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const holder = try holder_of(rt, state, "keyHolders", call.this, "KeyObject");
    const format = try optional_property(rt, argument(call, 0), "format");
    var bytes = copy_view_bytes(rt, field(rt, holder, "bytes")).?;
    defer bytes.deinit(runtime_state.system_allocator(rt));
    if (format == undefined_value or
        (value_module.is_string(format) and string.equals_latin1(rt, format, "buffer")))
    {
        const made = try buffer_from_bytes(rt, state, bytes.items);
        assert(value_module.is_object(made));
        return made;
    }
    if (value_module.is_string(format) and string.equals_latin1(rt, format, "jwk")) {
        const made = object.create_plain_object(rt);
        node_shared.define_data(rt, made, "kty", text(rt, "oct"), attribute.default_data);
        const encoded = try base64url_text(rt, state, bytes.items);
        node_shared.define_data(rt, made, "k", encoded, attribute.default_data);
        assert(value_module.is_object(made));
        return made;
    }
    return throw_invalid_arg_value_one_of(
        rt,
        "options.format",
        "undefined, 'buffer', 'jwk'",
        format,
    );
}

//
// Returns `bytes` as base64url text without padding.
//
pub fn base64url_text(rt: *Runtime, state: Value, bytes: []const u8) Thrown!Value {
    assert(value_module.is_object(state));
    const gpa = runtime_state.system_allocator(rt);
    const codec = std.base64.url_safe_no_pad.Encoder;
    const encoded = gpa.alloc(u8, codec.calcSize(bytes.len)) catch out_of_memory(rt);
    defer gpa.free(encoded);
    _ = codec.encode(encoded, bytes);
    const made = string.string_from_latin1(rt, encoded);
    assert(value_module.is_string(made));
    return made;
}

//
// Returns the bytes base64url text `value` holds, through Buffer.from.
//
pub fn base64url_bytes(
    rt: *Runtime,
    state: Value,
    value: Value,
) Thrown!std.ArrayList(u8) {
    assert(value_module.is_string(value));
    _ = state;
    const gpa = runtime_state.system_allocator(rt);
    var words: std.ArrayList(u8) = .empty;
    defer words.deinit(gpa);
    string.append_utf8(rt, &words, gpa, value, false) catch out_of_memory(rt);
    const codec = std.base64.url_safe_no_pad.Decoder;
    const size = codec.calcSizeForSlice(words.items) catch {
        var empty: std.ArrayList(u8) = .empty;
        empty.appendSlice(gpa, &.{}) catch out_of_memory(rt);
        return empty;
    };
    var bytes: std.ArrayList(u8) = .empty;
    bytes.resize(gpa, size) catch out_of_memory(rt);
    codec.decode(bytes.items, words.items) catch {
        bytes.clearRetainingCapacity();
    };
    assert(bytes.items.len <= 0x7fff_ffff);
    return bytes;
}

//
// KeyObject.prototype.equals(otherKeyObject): whether the two keys hold the
// same bytes and type.
//
pub fn key_equals_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const holder = try holder_of(rt, state, "keyHolders", call.this, "KeyObject");
    const other = (try key_holder_of(rt, state, argument(call, 0))) orelse {
        return throw_invalid_arg_type(
            rt,
            state,
            "otherKeyObject",
            text(rt, "KeyObject"),
            argument(call, 0),
        );
    };
    if (!field_is_text(rt, holder, "type", "secret") or
        !field_is_text(rt, other, "type", "secret"))
    {
        return false_value;
    }
    var first = copy_view_bytes(rt, field(rt, holder, "bytes")).?;
    defer first.deinit(runtime_state.system_allocator(rt));
    var second = copy_view_bytes(rt, field(rt, other, "bytes")).?;
    defer second.deinit(runtime_state.system_allocator(rt));
    if (core.timing_safe_equal(first.items, second.items)) {
        return true_value;
    }
    return false_value;
}

//
// KeyObject.prototype.toCryptoKey(algorithm, extractable, usages): the
// secret key as a Web Crypto CryptoKey for the algorithm named.
//
pub fn key_to_crypto_key_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const holder = try holder_of(rt, state, "keyHolders", call.this, "KeyObject");
    var bytes = copy_view_bytes(rt, field(rt, holder, "bytes")).?;
    defer bytes.deinit(runtime_state.system_allocator(rt));
    const made = import_secret_key(
        rt,
        state,
        argument(call, 0),
        bytes.items,
        conversions.to_boolean(argument(call, 1)),
        argument(call, 2),
    ) catch {
        const thrown = promise.take_exception(rt);
        return runtime_state.throw_value(rt, thrown);
    };
    assert(value_module.is_object(made));
    return made;
}

//
// KeyObject.from(key): a secret KeyObject holding a CryptoKey's bytes, as
// node converts a Web Crypto key. Another value throws node's error.
//
pub fn key_object_from_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const holder = (try crypto_key_holder_of(rt, state, argument(call, 0))) orelse {
        return throw_invalid_arg_type(
            rt,
            state,
            "key",
            text(rt, "CryptoKey"),
            argument(call, 0),
        );
    };
    var bytes = copy_view_bytes(rt, field(rt, holder, "bytes")).?;
    defer bytes.deinit(runtime_state.system_allocator(rt));
    const made = try make_secret_key(rt, state, bytes.items);
    assert(value_module.is_object(made));
    return made;
}

//
// Gives node:internal/util/comparisons the parts of a key, whose holder only this module reaches:
// type and bytes, and for a CryptoKey also algorithm, extractable and usagesMask, a bit for each
// usage. Undefined for anything else. Only the runtime calls it, through rt.key_parts_hook.
//
fn key_parts_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const key = argument(call, 0);
    if (try key_holder_of(rt, state, key)) |holder| {
        return holder;
    }
    const holder = try crypto_key_holder_of(rt, state, key) orelse return undefined_value;
    const parts = object.create_plain_object(rt);
    for ([_][]const u8{ "type", "bytes", "algorithm" }) |name| {
        set_field(rt, parts, name, field(rt, holder, name));
    }
    set_field_bool(rt, parts, "extractable", field_bool(rt, holder, "extractable"));
    var mask: u32 = 0;
    for (key_usage_names, 0..) |usage, index| {
        if (usages_hold(rt, field(rt, holder, "usages"), usage)) {
            mask |= @as(u32, 1) << @intCast(index);
        }
    }
    set_field_number(rt, parts, "usagesMask", @floatFromInt(mask));
    return parts;
}

//
// Every usage a CryptoKey can have.
//
const key_usage_names = [_][]const u8{
    "encrypt", "decrypt", "sign", "verify", "deriveKey", "deriveBits", "wrapKey", "unwrapKey",
};

//
// The KeyObject constructor: node refuses a direct call without a valid
// type, which only its own key creation gives.
//
pub fn key_object_constructor_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_VALUE");
    return node_shared.throw_node_error(
        rt,
        constructor,
        &.{ text(rt, "type"), argument(call, 0) },
    );
}

//
// Reads the type and options generateKey and generateKeySync take and
// returns the key length in bytes, validating as node does: hmac takes any
// length of at least 8 bits, aes takes 128, 192 or 256.
//
pub fn read_generate_key_length(
    rt: *Runtime,
    state: Value,
    type_value: Value,
    options: Value,
) Thrown!u64 {
    assert(value_module.is_object(state));
    const is_hmac = value_module.is_string(type_value) and
        string.equals_latin1(rt, type_value, "hmac");
    const is_aes = value_module.is_string(type_value) and
        string.equals_latin1(rt, type_value, "aes");
    if (!is_hmac and !is_aes) {
        const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_ARG_VALUE");
        return node_shared.throw_node_error(
            rt,
            constructor,
            &.{ text(rt, "type"), type_value },
        );
    }
    const given = try optional_property(rt, options, "length");
    if (is_aes) {
        if (value_module.is_number(given)) {
            const number = value_module.to_number_unchecked(given);
            if (number == 128 or number == 192 or number == 256) {
                return @intFromFloat(number / 8);
            }
        }
        return throw_invalid_arg_value_one_of(
            rt,
            "options.length",
            "128, 192, 256",
            given,
        );
    }
    if (!value_module.is_number(given)) {
        return throw_invalid_arg_type(rt, state, "options.length", text(rt, "number"), given);
    }
    const number = value_module.to_number_unchecked(given);
    if (!(number >= 8) or number > 2147483647) {
        return throw_out_of_range(
            rt,
            state,
            "options.length",
            ">= 8 && <= 2147483647",
            given,
        );
    }
    assert(number >= 8);
    return @intFromFloat(@ceil(number / 8));
}

//
// crypto.generateKeySync(type, options): a secret KeyObject of random bytes
// for hmac or aes.
//
pub fn generate_key_sync_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const length = try read_generate_key_length(rt, state, argument(call, 0), argument(call, 1));
    const gpa = runtime_state.system_allocator(rt);
    const bytes = gpa.alloc(u8, length) catch out_of_memory(rt);
    defer gpa.free(bytes);
    fill_random(rt, bytes);
    const made = try make_secret_key(rt, state, bytes);
    assert(value_module.is_object(made));
    return made;
}

//
// crypto.generateKey(type, options, callback): the secret KeyObject through
// the callback after the current turn. Validation throws synchronously, as
// node's does.
//
pub fn generate_key_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const callback = try read_callback(rt, state, argument(call, 2), true);
    const made = try generate_key_sync_body(rt, call);
    try queue_callback(rt, state, callback, &.{ null_value, made });
    return undefined_value;
}

//
// The canonical name of a Web Crypto algorithm `value` names, as a string or
// an object with a name property, matched case-insensitively, or null when
// the name is not one jsn implements. The returned name is a constant.
//
pub fn web_algorithm_name(rt: *Runtime, value: Value) Thrown!?[]const u8 {
    assert(value != value_module.empty_value);
    var name_value = value;
    if (value_module.is_object(value)) {
        name_value = try optional_property(rt, value, "name");
    }
    if (!value_module.is_string(name_value)) {
        return null;
    }
    var name = text_bytes(rt, name_value);
    defer name.deinit(runtime_state.system_allocator(rt));
    const names = [_][]const u8{
        "HMAC", "AES-GCM", "AES-CTR", "AES-CBC", "AES-KW", "PBKDF2", "HKDF",
        "SHA-1", "SHA-256", "SHA-384", "SHA-512",
    };
    for (names) |candidate| {
        if (std.ascii.eqlIgnoreCase(name.items, candidate)) {
            return candidate;
        }
    }
    return null;
}

//
// Returns the hash algorithm a Web Crypto hash name gives, or null when it
// is not a SHA name jsn implements for Web Crypto.
//
pub fn web_hash_algorithm(name: []const u8) ?core.HashAlgorithm {
    assert(name.len > 0);
    if (std.ascii.eqlIgnoreCase(name, "SHA-1")) {
        return .sha1;
    }
    if (std.ascii.eqlIgnoreCase(name, "SHA-256")) {
        return .sha256;
    }
    if (std.ascii.eqlIgnoreCase(name, "SHA-384")) {
        return .sha384;
    }
    if (std.ascii.eqlIgnoreCase(name, "SHA-512")) {
        return .sha512;
    }
    return null;
}

//
// Throws the DOMException a Web Crypto operation rejects with, for the
// caller to turn into a rejected promise.
//
pub fn throw_dom_exception(
    rt: *Runtime,
    state: Value,
    name: []const u8,
    message: []const u8,
) Thrown {
    assert(name.len > 0);
    const made = try make_dom_exception(rt, state, name, message);
    assert(value_module.is_object(made));
    return runtime_state.throw_value(rt, made);
}

//
// Returns the usages array a Web Crypto operation takes, validating each
// usage against the ones `allowed` lists for the algorithm. An empty list
// for a secret key throws node's SyntaxError, as does an unknown usage.
//
pub fn read_usages(
    rt: *Runtime,
    state: Value,
    algorithm_name: []const u8,
    value: Value,
    allowed: []const []const u8,
) Thrown!Value {
    assert(algorithm_name.len > 0);
    assert(allowed.len > 0);
    const made = node_shared.make_array(rt);
    if (!value_module.is_object(value)) {
        return throw_dom_exception(rt, state, "SyntaxError", "Usages must be an array");
    }
    const length = try node_shared.array_length(rt, value);
    var index: u64 = 0;
    while (index < length) : (index += 1) {
        const usage = try node_shared.array_at(rt, value, index);
        var known = false;
        if (value_module.is_string(usage)) {
            for (allowed) |candidate| {
                if (string.equals_latin1(rt, usage, candidate)) {
                    known = true;
                }
            }
        }
        if (!known) {
            var message: errors.MessageText = .empty;
            defer message.deinit(runtime_state.system_allocator(rt));
            errors.append_text(rt, &message, "Unsupported key usage for ");
            errors.append_text(rt, &message, algorithm_name);
            errors.append_text(rt, &message, " key");
            const made_error = try make_dom_exception_words(
                rt,
                state,
                "SyntaxError",
                message_value(rt, &message),
            );
            return runtime_state.throw_value(rt, made_error);
        }
        array_module.append(rt, made, usage);
    }
    if (length == 0) {
        return throw_dom_exception(
            rt,
            state,
            "SyntaxError",
            "Usages cannot be empty when importing a secret key.",
        );
    }
    assert(node_shared.array_length(rt, made) catch unreachable == length);
    return made;
}

//
// Returns whether the usages array `usages` holds `usage`.
//
pub fn usages_hold(rt: *Runtime, usages: Value, usage: []const u8) bool {
    assert(usage.len > 0);
    assert(value_module.is_object(usages));
    const length = node_shared.array_length(rt, usages) catch unreachable;
    var index: u64 = 0;
    while (index < length) : (index += 1) {
        const held = node_shared.array_at(rt, usages, index) catch unreachable;
        if (value_module.is_string(held) and string.equals_latin1(rt, held, usage)) {
            return true;
        }
    }
    return false;
}

//
// Makes a CryptoKey holding `bytes` for the algorithm record `algorithm`,
// which carries the algorithm name, the hash algorithm for HMAC, and the
// algorithm object the key gives back. The holder keeps the bytes, the
// extractable flag and the usages.
//
pub fn make_crypto_key(
    rt: *Runtime,
    state: Value,
    algorithm: Value,
    bytes: []const u8,
    extractable: bool,
    usages: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    assert(value_module.is_object(algorithm));
    const constructor = try node_shared.state_get(rt, state, "CryptoKey");
    const prototype = try property(rt, constructor, "prototype");
    const made = object.create_object(rt, prototype);
    const holder = make_record(rt);
    set_field(rt, holder, "state", state);
    set_field(rt, holder, "type", text(rt, "secret"));
    set_field(rt, holder, "algorithm", algorithm);
    set_field(rt, holder, "bytes", try buffer_from_bytes(rt, state, bytes));
    set_field_bool(rt, holder, "extractable", extractable);
    set_field(rt, holder, "usages", usages);
    const holders = try node_shared.state_get(rt, state, "cryptoKeyHolders");
    _ = try node_shared.call_weak_map(rt, holders, "set", &.{ made, holder });
    try define_brand(rt, state, made, "cryptoKeyBrand");
    assert(value_module.is_object(made));
    return made;
}

//
// Returns the holder record of a CryptoKey, or null when `value` is not one
// this module made.
//
pub fn crypto_key_holder_of(rt: *Runtime, state: Value, value: Value) Thrown!?Value {
    assert(value_module.is_object(state));
    if (!value_module.is_object(value)) {
        return null;
    }
    const holders = try node_shared.state_get(rt, state, "cryptoKeyHolders");
    const held = try node_shared.call_weak_map(rt, holders, "get", &.{value});
    if (held == undefined_value) {
        return null;
    }
    assert(value_module.is_object(held));
    return held;
}

//
// Makes the algorithm object a CryptoKey gives: the name, the length in
// bits for HMAC and AES, and the hash object for HMAC, in node's order. The
// record also carries the name and hash for the operations to read.
//
pub fn make_algorithm_object(
    rt: *Runtime,
    name: []const u8,
    length_bits: u32,
    hash_name: []const u8,
) Value {
    assert(name.len > 0);
    const made = object.create_plain_object(rt);
    node_shared.define_data(rt, made, "name", text(rt, name), attribute.default_data);
    if (length_bits > 0) {
        node_shared.define_data(
            rt,
            made,
            "length",
            value_module.from_number(@floatFromInt(length_bits)),
            attribute.default_data,
        );
    }
    if (hash_name.len > 0) {
        const hash = object.create_plain_object(rt);
        node_shared.define_data(rt, hash, "name", text(rt, hash_name), attribute.default_data);
        node_shared.define_data(rt, made, "hash", hash, attribute.default_data);
    }
    assert(value_module.is_object(made));
    return made;
}

//
// Imports secret key bytes for the algorithm `algorithm_value` names, as
// subtle.importKey and KeyObject.toCryptoKey do, validating the key length
// and usages for the algorithm.
//
pub fn import_secret_key(
    rt: *Runtime,
    state: Value,
    algorithm_value: Value,
    bytes: []const u8,
    extractable: bool,
    usages_value: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    const name = (try web_algorithm_name(rt, algorithm_value)) orelse {
        return throw_dom_exception(rt, state, "NotSupportedError", "Unrecognized algorithm name");
    };
    if (std.mem.eql(u8, name, "HMAC")) {
        const hash_value = try optional_property(rt, algorithm_value, "hash");
        const hash_name = (try web_algorithm_name(rt, hash_value)) orelse {
            return throw_dom_exception(
                rt,
                state,
                "NotSupportedError",
                "Unrecognized algorithm name",
            );
        };
        const hash_algorithm = web_hash_algorithm(hash_name) orelse {
            return throw_dom_exception(
                rt,
                state,
                "NotSupportedError",
                "Unrecognized algorithm name",
            );
        };
        const usages = try read_usages(rt, state, name, usages_value, &.{ "sign", "verify" });
        const algorithm = make_algorithm_object(rt, name, @intCast(bytes.len * 8), hash_name);
        const made = try make_crypto_key(rt, state, algorithm, bytes, extractable, usages);
        const holder = (try crypto_key_holder_of(rt, state, made)).?;
        set_field_number(rt, holder, "hashAlgorithm", @floatFromInt(@intFromEnum(hash_algorithm)));
        set_field(rt, holder, "algorithmName", text(rt, name));
        return made;
    }
    if (std.mem.startsWith(u8, name, "AES-")) {
        if (bytes.len != 16 and bytes.len != 24 and bytes.len != 32) {
            return throw_dom_exception(rt, state, "DataError", "Invalid key length");
        }
        var allowed: []const []const u8 = &.{ "encrypt", "decrypt", "wrapKey", "unwrapKey" };
        if (std.mem.eql(u8, name, "AES-KW")) {
            allowed = &.{ "wrapKey", "unwrapKey" };
        }
        const usages = try read_usages(rt, state, name, usages_value, allowed);
        const algorithm = make_algorithm_object(rt, name, @intCast(bytes.len * 8), "");
        const made = try make_crypto_key(rt, state, algorithm, bytes, extractable, usages);
        const holder = (try crypto_key_holder_of(rt, state, made)).?;
        set_field(rt, holder, "algorithmName", text(rt, name));
        return made;
    }
    if (std.mem.eql(u8, name, "PBKDF2") or std.mem.eql(u8, name, "HKDF")) {
        const usages = try read_usages(
            rt,
            state,
            name,
            usages_value,
            &.{ "deriveKey", "deriveBits" },
        );
        const algorithm = make_algorithm_object(rt, name, 0, "");
        const made = try make_crypto_key(rt, state, algorithm, bytes, false, usages);
        const holder = (try crypto_key_holder_of(rt, state, made)).?;
        set_field(rt, holder, "algorithmName", text(rt, name));
        return made;
    }
    return throw_dom_exception(rt, state, "NotSupportedError", "Unrecognized algorithm name");
}

//
// CryptoKey.prototype.type: secret for every key jsn makes.
//
pub fn crypto_key_type_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const holder = try holder_of(rt, state, "cryptoKeyHolders", call.this, "CryptoKey");
    const made = field(rt, holder, "type");
    assert(value_module.is_string(made));
    return made;
}

//
// CryptoKey.prototype.extractable: whether exportKey may read the key.
//
pub fn crypto_key_extractable_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const holder = try holder_of(rt, state, "cryptoKeyHolders", call.this, "CryptoKey");
    if (field_bool(rt, holder, "extractable")) {
        return true_value;
    }
    return false_value;
}

//
// CryptoKey.prototype.algorithm: the algorithm object the key was made
// with.
//
pub fn crypto_key_algorithm_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const holder = try holder_of(rt, state, "cryptoKeyHolders", call.this, "CryptoKey");
    const made = field(rt, holder, "algorithm");
    assert(value_module.is_object(made));
    return made;
}

//
// CryptoKey.prototype.usages: a copy of the usages array, as node gives a
// fresh array on every read.
//
pub fn crypto_key_usages_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const holder = try holder_of(rt, state, "cryptoKeyHolders", call.this, "CryptoKey");
    const made = try node_shared.array_copy(rt, field(rt, holder, "usages"));
    assert(value_module.is_object(made));
    return made;
}

//
// The Crypto, SubtleCrypto and CryptoKey constructors: illegal to call, as
// node's are.
//
pub fn illegal_constructor_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const constructor = try node_shared.state_get(rt, state, "ERR_ILLEGAL_CONSTRUCTOR");
    return node_shared.throw_node_error(rt, constructor, &.{});
}

//
// Returns the holder of the subtle instance a method was called on, throwing
// ERR_INVALID_THIS when `this` is not the subtle object, as node does.
//
pub fn subtle_holder(rt: *Runtime, state: Value, call: *const NativeCall) Thrown!Value {
    assert(value_module.is_object(state));
    const subtle = try node_shared.state_get(rt, state, "subtle");
    if (call.this != subtle) {
        const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_THIS");
        return node_shared.throw_node_error(rt, constructor, &.{text(rt, "SubtleCrypto")});
    }
    assert(value_module.is_object(subtle));
    return subtle;
}

//
// Runs a subtle operation and gives its result as a resolved promise, or
// its error as a rejected one. The operation is a function taking the state
// and the call.
//
pub fn subtle_result(
    rt: *Runtime,
    state: Value,
    call: *const NativeCall,
    comptime operation: fn (*Runtime, Value, *const NativeCall) Thrown!Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    _ = try subtle_holder(rt, state, call);
    const made = operation(rt, state, call) catch {
        const thrown = promise.take_exception(rt);
        return promise_reject_value(rt, thrown);
    };
    return promise_resolve_value(rt, made);
}

//
// subtle.digest(algorithm, data): the digest as an ArrayBuffer.
//
pub fn subtle_digest_operation(rt: *Runtime, state: Value, call: *const NativeCall) Thrown!Value {
    const name = (try web_algorithm_name(rt, argument(call, 0))) orelse {
        return throw_dom_exception(rt, state, "NotSupportedError", "Unrecognized algorithm name");
    };
    const algorithm = web_hash_algorithm(name) orelse {
        return throw_dom_exception(rt, state, "NotSupportedError", "Unrecognized algorithm name");
    };
    var data = read_view_argument(rt, state, "data", argument(call, 1)) catch {
        _ = promise.take_exception(rt);
        return throw_coded_error(
            rt,
            "TypeError",
            "ERR_INVALID_ARG_TYPE",
            "Failed to execute 'digest' on 'SubtleCrypto': 2nd argument is not " ++
                "instance of ArrayBuffer, Buffer, TypedArray, or DataView.",
        );
    };
    defer data.deinit(runtime_state.system_allocator(rt));
    var out = [_]u8{0} ** 64;
    const length = core.hash_digest_length(algorithm);
    core.hash_once(algorithm, data.items, out[0..length]);
    const made = try array_buffer_from_bytes(rt, out[0..length]);
    assert(value_module.is_object(made));
    return made;
}

//
// SubtleCrypto.prototype.digest: the promise form of subtle_digest_operation.
//
pub fn subtle_digest_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    return subtle_result(rt, state, call, subtle_digest_operation);
}

//
// Returns the CryptoKey holder an operation takes, checking the key's
// algorithm name and that its usages hold `usage`, with node's
// InvalidAccessError for a mismatch.
//
pub fn read_crypto_key(
    rt: *Runtime,
    state: Value,
    value: Value,
    algorithm_name: []const u8,
    usage: []const u8,
) Thrown!Value {
    assert(algorithm_name.len > 0);
    assert(usage.len > 0);
    const holder = (try crypto_key_holder_of(rt, state, value)) orelse {
        return throw_dom_exception(rt, state, "InvalidAccessError", "Key algorithm mismatch");
    };
    if (!field_is_text(rt, holder, "algorithmName", algorithm_name)) {
        return throw_dom_exception(rt, state, "InvalidAccessError", "Key algorithm mismatch");
    }
    if (!usages_hold(rt, field(rt, holder, "usages"), usage)) {
        return throw_dom_exception(rt, state, "InvalidAccessError", "Key algorithm mismatch");
    }
    assert(value_module.is_object(holder));
    return holder;
}

//
// subtle.sign(algorithm, key, data): the HMAC of the data as an ArrayBuffer.
//
pub fn subtle_sign_operation(rt: *Runtime, state: Value, call: *const NativeCall) Thrown!Value {
    const name = (try web_algorithm_name(rt, argument(call, 0))) orelse {
        return throw_dom_exception(rt, state, "NotSupportedError", "Unrecognized algorithm name");
    };
    if (!std.mem.eql(u8, name, "HMAC")) {
        return throw_dom_exception(rt, state, "NotSupportedError", "Unrecognized algorithm name");
    }
    const holder = try read_crypto_key(rt, state, argument(call, 1), name, "sign");
    var key = copy_view_bytes(rt, field(rt, holder, "bytes")).?;
    defer key.deinit(runtime_state.system_allocator(rt));
    var data = try read_view_argument(rt, state, "data", argument(call, 2));
    defer data.deinit(runtime_state.system_allocator(rt));
    const algorithm: core.HashAlgorithm = @enumFromInt(
        @as(u8, @intFromFloat(field_number(rt, holder, "hashAlgorithm"))),
    );
    var out = [_]u8{0} ** 64;
    const length = core.hash_digest_length(algorithm);
    core.hmac_once(algorithm, key.items, data.items, out[0..length]);
    const made = try array_buffer_from_bytes(rt, out[0..length]);
    assert(value_module.is_object(made));
    return made;
}

//
// SubtleCrypto.prototype.sign: the promise form of subtle_sign_operation.
//
pub fn subtle_sign_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    return subtle_result(rt, state, call, subtle_sign_operation);
}

//
// subtle.verify(algorithm, key, signature, data): whether the HMAC signature
// matches, compared in constant time.
//
pub fn subtle_verify_operation(rt: *Runtime, state: Value, call: *const NativeCall) Thrown!Value {
    const name = (try web_algorithm_name(rt, argument(call, 0))) orelse {
        return throw_dom_exception(rt, state, "NotSupportedError", "Unrecognized algorithm name");
    };
    if (!std.mem.eql(u8, name, "HMAC")) {
        return throw_dom_exception(rt, state, "NotSupportedError", "Unrecognized algorithm name");
    }
    const holder = try read_crypto_key(rt, state, argument(call, 1), name, "verify");
    var key = copy_view_bytes(rt, field(rt, holder, "bytes")).?;
    defer key.deinit(runtime_state.system_allocator(rt));
    var signature = try read_view_argument(rt, state, "signature", argument(call, 2));
    defer signature.deinit(runtime_state.system_allocator(rt));
    var data = try read_view_argument(rt, state, "data", argument(call, 3));
    defer data.deinit(runtime_state.system_allocator(rt));
    const algorithm: core.HashAlgorithm = @enumFromInt(
        @as(u8, @intFromFloat(field_number(rt, holder, "hashAlgorithm"))),
    );
    var out = [_]u8{0} ** 64;
    const length = core.hash_digest_length(algorithm);
    core.hmac_once(algorithm, key.items, data.items, out[0..length]);
    if (core.timing_safe_equal(out[0..length], signature.items)) {
        return true_value;
    }
    return false_value;
}

//
// SubtleCrypto.prototype.verify: the promise form of
// subtle_verify_operation.
//
pub fn subtle_verify_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    return subtle_result(rt, state, call, subtle_verify_operation);
}

//
// Reads the iv an AES operation's algorithm object holds, throwing node's
// missing-option error when there is none, and the additional data and tag
// length for AES-GCM.
//
pub fn read_aes_parameters(
    rt: *Runtime,
    state: Value,
    algorithm_value: Value,
    name: []const u8,
) Thrown!struct { iv: std.ArrayList(u8), aad: std.ArrayList(u8), tag_length: u32 } {
    assert(name.len > 0);
    var iv_name: []const u8 = "iv";
    if (std.mem.eql(u8, name, "AES-CTR")) {
        iv_name = "counter";
    }
    const iv_value = try optional_property(rt, algorithm_value, iv_name);
    if (iv_value == undefined_value) {
        var message: errors.MessageText = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        errors.append_text(
            rt,
            &message,
            "Failed to normalize algorithm: passed algorithm cannot be converted to '",
        );
        if (std.mem.eql(u8, name, "AES-GCM")) {
            errors.append_text(
                rt,
                &message,
                "AeadParams' because 'iv' is required in 'AeadParams'.",
            );
        } else if (std.mem.eql(u8, name, "AES-CTR")) {
            errors.append_text(
                rt,
                &message,
                "AesCtrParams' because 'counter' is required in 'AesCtrParams'.",
            );
        } else {
            errors.append_text(
                rt,
                &message,
                "AesCbcParams' because 'iv' is required in 'AesCbcParams'.",
            );
        }
        const made = try make_coded_error(rt, "TypeError", "ERR_MISSING_OPTION", "Missing option");
        try set_property(rt, made, "message", message_value(rt, &message));
        return runtime_state.throw_value(rt, made);
    }
    var iv = try read_view_argument(rt, state, iv_name, iv_value);
    errdefer iv.deinit(runtime_state.system_allocator(rt));
    var aad: std.ArrayList(u8) = .empty;
    errdefer aad.deinit(runtime_state.system_allocator(rt));
    const aad_value = try optional_property(rt, algorithm_value, "additionalData");
    if (aad_value != undefined_value) {
        aad = try read_view_argument(rt, state, "additionalData", aad_value);
    }
    var tag_length: u32 = 16;
    const given = try optional_property(rt, algorithm_value, "tagLength");
    if (given != undefined_value) {
        if (!value_module.is_number(given)) {
            return throw_dom_exception(rt, state, "OperationError", "Invalid tag length");
        }
        const bits = value_module.to_number_unchecked(given);
        const valid = bits == 32 or bits == 64 or bits == 96 or bits == 104 or
            bits == 112 or bits == 120 or bits == 128;
        if (!valid) {
            var message: errors.MessageText = .empty;
            defer message.deinit(runtime_state.system_allocator(rt));
            var digits: [32]u8 = undefined;
            const written = std.fmt.bufPrint(&digits, "{d}", .{bits});
            errors.append_text(rt, &message, written catch unreachable);
            errors.append_text(rt, &message, " is not a valid AES-GCM tag length");
            const made = try make_dom_exception_words(
                rt,
                state,
                "OperationError",
                message_value(rt, &message),
            );
            return runtime_state.throw_value(rt, made);
        }
        tag_length = @intFromFloat(bits / 8);
    }
    assert(tag_length >= 4 and tag_length <= 16);
    return .{ .iv = iv, .aad = aad, .tag_length = tag_length };
}

//
// Runs an AES encrypt or decrypt for a subtle operation and returns the
// output bytes in a list the caller frees. AES-GCM appends or checks the
// tag.
//
pub fn run_aes_operation(
    rt: *Runtime,
    state: Value,
    name: []const u8,
    algorithm_value: Value,
    key: []const u8,
    data: []const u8,
    encrypting: bool,
) Thrown!std.ArrayList(u8) {
    assert(name.len > 0);
    assert(key.len == 16 or key.len == 24 or key.len == 32);
    var parameters = try read_aes_parameters(rt, state, algorithm_value, name);
    defer parameters.iv.deinit(runtime_state.system_allocator(rt));
    defer parameters.aad.deinit(runtime_state.system_allocator(rt));
    if (std.mem.eql(u8, name, "AES-CTR")) {
        return run_aes_ctr(rt, state, algorithm_value, key, data, parameters.iv.items);
    }
    const mode: core.CipherMode = if (std.mem.eql(u8, name, "AES-GCM"))
        .gcm
    else
        .cbc;
    if (mode != .gcm and parameters.iv.items.len != 16) {
        return throw_dom_exception(rt, state, "OperationError", "Invalid iv length");
    }
    const gpa = runtime_state.system_allocator(rt);
    const cipher = if (encrypting)
        core.Cipher.init_encrypt(mode, key, parameters.iv.items, gpa)
    else
        core.Cipher.init_decrypt(mode, key, parameters.iv.items, gpa);
    var held = cipher catch {
        return throw_dom_exception(rt, state, "OperationError", "The operation failed");
    };
    defer held.deinit();
    held.tag_length = parameters.tag_length;
    if (mode == .gcm) {
        held.set_aad(parameters.aad.items);
    }
    var input = data;
    if (mode == .gcm and !encrypting) {
        if (data.len < parameters.tag_length) {
            return throw_dom_exception(
                rt,
                state,
                "OperationError",
                "The operation failed for an operation-specific reason",
            );
        }
        held.set_auth_tag(data[data.len - parameters.tag_length ..]);
        input = data[0 .. data.len - parameters.tag_length];
    }
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    out.resize(gpa, input.len + 64) catch out_of_memory(rt);
    const written = held.update(input, out.items);
    const last = held.final(out.items[written..]) catch {
        return throw_dom_exception(
            rt,
            state,
            "OperationError",
            "The operation failed for an operation-specific reason",
        );
    };
    out.shrinkRetainingCapacity(written + last);
    if (mode == .gcm and encrypting) {
        const tag = held.auth_tag();
        out.appendSlice(gpa, tag[0..parameters.tag_length]) catch out_of_memory(rt);
    }
    assert(out.items.len <= data.len + 64);
    return out;
}

//
// AES_CTR_Cipher: encrypts or decrypts `data`, which CTR mode does alike. The last `length` bits
// of the 16-byte counter block count, and go round to zero while the bits before them stay.
//
fn run_aes_ctr(
    rt: *Runtime,
    state: Value,
    algorithm_value: Value,
    key: []const u8,
    data: []const u8,
    counter: []const u8,
) Thrown!std.ArrayList(u8) {
    const length = try read_counter_length(rt, state, algorithm_value, counter);
    const gpa = runtime_state.system_allocator(rt);
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    // A cipher asks for 32 bytes more than it writes.
    out.resize(gpa, data.len + 32) catch out_of_memory(rt);
    const counter_mask: u128 = if (length == 128) std.math.maxInt(u128) else (@as(u128, 1) << @intCast(length)) - 1;
    const block = std.mem.readInt(u128, counter[0..16], .big);
    const output_blocks: u128 = std.math.divCeil(u128, data.len, 16) catch unreachable;
    // As in Chromium: more blocks than the counter has values would use one twice.
    if (output_blocks > 0 and output_blocks - 1 > counter_mask) {
        return throw_dom_exception(rt, state, "OperationError", "The operation failed for an operation-specific reason");
    }
    const blocks_until_reset = counter_mask - (block & counter_mask);
    var first_length = data.len;
    if (output_blocks > 0 and output_blocks - 1 > blocks_until_reset) {
        first_length = @intCast((blocks_until_reset + 1) * 16);
    }
    aes_ctr_part(rt, key, block, data[0..first_length], out.items);
    if (first_length < data.len) {
        aes_ctr_part(rt, key, block & ~counter_mask, data[first_length..], out.items[first_length..]);
    }
    out.shrinkRetainingCapacity(data.len);
    return out;
}

//
// Runs AES-CTR over `input` from the counter block `block`, a part whose counter doesn't go round.
//
fn aes_ctr_part(rt: *Runtime, key: []const u8, block: u128, input: []const u8, out: []u8) void {
    assert(out.len >= input.len + 32);
    const gpa = runtime_state.system_allocator(rt);
    var counter: [16]u8 = undefined;
    std.mem.writeInt(u128, &counter, block, .big);
    var cipher = core.Cipher.init_encrypt(.ctr, key, &counter, gpa) catch unreachable;
    defer cipher.deinit();
    const written = cipher.update(input, out);
    assert(written == input.len);
}

//
// Reads the `length` an AesCtrParams must have: how many of the counter's last bits count, 1 to
// 128. The errors are those of node's converter: the counter's, then the length's.
//
fn read_counter_length(rt: *Runtime, state: Value, algorithm_value: Value, counter: []const u8) Thrown!u32 {
    if (counter.len != 16) {
        return throw_dom_exception(rt, state, "OperationError", "algorithm.counter must contain exactly 16 bytes");
    }
    const prefix = "Failed to normalize algorithm: ";
    const given = try optional_property(rt, algorithm_value, "length");
    if (given == undefined_value) {
        return throw_coded_error(rt, "TypeError", "ERR_MISSING_OPTION", prefix ++
            "passed algorithm cannot be converted to 'AesCtrParams' because 'length' is required in 'AesCtrParams'.");
    }
    const number = try conversions.to_number(rt, given);
    if (!std.math.isFinite(number)) {
        return throw_coded_error(rt, "TypeError", "ERR_INVALID_ARG_TYPE", prefix ++
            "length in passed algorithm is not a finite number.");
    }
    const length = @trunc(number);
    if (length < 0 or length > 255) {
        return throw_coded_error(rt, "TypeError", "ERR_OUT_OF_RANGE", prefix ++
            "length in passed algorithm is outside the expected range of 0 to 255.");
    }
    if (length == 0 or length > 128) {
        return throw_dom_exception(rt, state, "OperationError", "AES-CTR algorithm.length must be between 1 and 128");
    }
    return @intFromFloat(length);
}

//
// subtle.encrypt(algorithm, key, data) and subtle.decrypt, for AES-GCM,
// AES-CTR and AES-CBC, giving an ArrayBuffer.
//
pub fn subtle_cipher_operation(
    rt: *Runtime,
    state: Value,
    call: *const NativeCall,
    encrypting: bool,
) Thrown!Value {
    const name = (try web_algorithm_name(rt, argument(call, 0))) orelse {
        return throw_dom_exception(rt, state, "NotSupportedError", "Unrecognized algorithm name");
    };
    if (!std.mem.startsWith(u8, name, "AES-") or std.mem.eql(u8, name, "AES-KW")) {
        return throw_dom_exception(rt, state, "NotSupportedError", "Unrecognized algorithm name");
    }
    var usage: []const u8 = "decrypt";
    if (encrypting) {
        usage = "encrypt";
    }
    const holder = try read_crypto_key(rt, state, argument(call, 1), name, usage);
    var key = copy_view_bytes(rt, field(rt, holder, "bytes")).?;
    defer key.deinit(runtime_state.system_allocator(rt));
    var data = try read_view_argument(rt, state, "data", argument(call, 2));
    defer data.deinit(runtime_state.system_allocator(rt));
    var out = try run_aes_operation(
        rt,
        state,
        name,
        argument(call, 0),
        key.items,
        data.items,
        encrypting,
    );
    defer out.deinit(runtime_state.system_allocator(rt));
    const made = try array_buffer_from_bytes(rt, out.items);
    assert(value_module.is_object(made));
    return made;
}

//
// SubtleCrypto.prototype.encrypt: the promise form of the AES operations.
//
pub fn subtle_encrypt_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    _ = try subtle_holder(rt, state, call);
    const made = subtle_cipher_operation(rt, state, call, true) catch {
        const thrown = promise.take_exception(rt);
        return promise_reject_value(rt, thrown);
    };
    return promise_resolve_value(rt, made);
}

//
// SubtleCrypto.prototype.decrypt: the promise form of the AES operations.
//
pub fn subtle_decrypt_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    _ = try subtle_holder(rt, state, call);
    const made = subtle_cipher_operation(rt, state, call, false) catch {
        const thrown = promise.take_exception(rt);
        return promise_reject_value(rt, thrown);
    };
    return promise_resolve_value(rt, made);
}

//
// subtle.generateKey(algorithm, extractable, usages): a fresh secret key for
// HMAC or an AES form, with the length the algorithm object gives or the
// hash length for HMAC.
//
pub fn subtle_generate_key_operation(
    rt: *Runtime,
    state: Value,
    call: *const NativeCall,
) Thrown!Value {
    const algorithm_value = argument(call, 0);
    const name = (try web_algorithm_name(rt, algorithm_value)) orelse {
        return throw_dom_exception(rt, state, "NotSupportedError", "Unrecognized algorithm name");
    };
    const extractable = conversions.to_boolean(argument(call, 1));
    var length_bits: u32 = 0;
    const given_length = try optional_property(rt, algorithm_value, "length");
    if (given_length != undefined_value) {
        if (!value_module.is_number(given_length)) {
            return throw_dom_exception(rt, state, "OperationError", "Invalid key length");
        }
        const number = value_module.to_number_unchecked(given_length);
        if (number < 0 or number > 8192 or number != @floor(number)) {
            return throw_dom_exception(rt, state, "OperationError", "Invalid key length");
        }
        length_bits = @intFromFloat(number);
    }
    if (std.mem.eql(u8, name, "HMAC")) {
        const hash_value = try optional_property(rt, algorithm_value, "hash");
        const hash_name = (try web_algorithm_name(rt, hash_value)) orelse {
            return throw_dom_exception(
                rt,
                state,
                "NotSupportedError",
                "Unrecognized algorithm name",
            );
        };
        const hash_algorithm = web_hash_algorithm(hash_name) orelse {
            return throw_dom_exception(
                rt,
                state,
                "NotSupportedError",
                "Unrecognized algorithm name",
            );
        };
        if (length_bits == 0) {
            length_bits = core.hash_block_length(hash_algorithm) * 8;
        }
        const gpa = runtime_state.system_allocator(rt);
        const bytes = gpa.alloc(u8, (length_bits + 7) / 8) catch out_of_memory(rt);
        defer gpa.free(bytes);
        fill_random(rt, bytes);
        const made = try import_secret_key(
            rt,
            state,
            algorithm_value,
            bytes,
            extractable,
            argument(call, 2),
        );
        assert(value_module.is_object(made));
        return made;
    }
    if (std.mem.startsWith(u8, name, "AES-")) {
        if (given_length == undefined_value) {
            return throw_coded_error(
                rt,
                "TypeError",
                "ERR_MISSING_OPTION",
                "Failed to normalize algorithm: passed algorithm cannot be converted " ++
                    "to 'AesKeyGenParams' because 'length' is required in 'AesKeyGenParams'.",
            );
        }
        if (length_bits != 128 and length_bits != 192 and length_bits != 256) {
            return throw_dom_exception(
                rt,
                state,
                "OperationError",
                "AES key length must be 128, 192, or 256 bits",
            );
        }
        const gpa = runtime_state.system_allocator(rt);
        const bytes = gpa.alloc(u8, length_bits / 8) catch out_of_memory(rt);
        defer gpa.free(bytes);
        fill_random(rt, bytes);
        const made = try import_secret_key(
            rt,
            state,
            algorithm_value,
            bytes,
            extractable,
            argument(call, 2),
        );
        assert(value_module.is_object(made));
        return made;
    }
    return throw_dom_exception(rt, state, "NotSupportedError", "Unrecognized algorithm name");
}

//
// SubtleCrypto.prototype.generateKey: the promise form of
// subtle_generate_key_operation.
//
pub fn subtle_generate_key_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    return subtle_result(rt, state, call, subtle_generate_key_operation);
}

//
// subtle.importKey(format, keyData, algorithm, extractable, usages): a
// secret key from raw bytes or a JWK object.
//
pub fn subtle_import_key_operation(
    rt: *Runtime,
    state: Value,
    call: *const NativeCall,
) Thrown!Value {
    const format = argument(call, 0);
    const is_raw = value_module.is_string(format) and string.equals_latin1(rt, format, "raw");
    const is_jwk = value_module.is_string(format) and string.equals_latin1(rt, format, "jwk");
    if (!is_raw and !is_jwk) {
        if (value_module.is_string(format) and
            (string.equals_latin1(rt, format, "pkcs8") or
                string.equals_latin1(rt, format, "spki")))
        {
            var message: errors.MessageText = .empty;
            defer message.deinit(runtime_state.system_allocator(rt));
            errors.append_text(rt, &message, "Unable to import ");
            const algorithm_name = try web_algorithm_name(rt, argument(call, 2));
            errors.append_text(rt, &message, algorithm_name orelse "secret key");
            errors.append_text(rt, &message, " using ");
            errors.append_string(rt, &message, format);
            errors.append_text(rt, &message, " format");
            const made = try make_dom_exception_words(
                rt,
                state,
                "NotSupportedError",
                message_value(rt, &message),
            );
            return runtime_state.throw_value(rt, made);
        }
        var message: errors.MessageText = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        errors.append_text(
            rt,
            &message,
            "Failed to execute 'importKey' on 'SubtleCrypto': 1st argument ",
        );
        append_received_short(rt, &message, format);
        errors.append_text(rt, &message, " is not a valid enum value of type KeyFormat.");
        const made = try make_coded_error(
            rt,
            "TypeError",
            "ERR_INVALID_ARG_VALUE",
            "Invalid format",
        );
        try set_property(rt, made, "message", message_value(rt, &message));
        return runtime_state.throw_value(rt, made);
    }
    var bytes: std.ArrayList(u8) = undefined;
    if (is_raw) {
        bytes = try read_view_argument(rt, state, "keyData", argument(call, 1));
    } else {
        const encoded = try optional_property(rt, argument(call, 1), "k");
        if (!value_module.is_string(encoded)) {
            return throw_dom_exception(rt, state, "DataError", "Invalid JWK");
        }
        bytes = try base64url_bytes(rt, state, encoded);
    }
    defer bytes.deinit(runtime_state.system_allocator(rt));
    const made = try import_secret_key(
        rt,
        state,
        argument(call, 2),
        bytes.items,
        conversions.to_boolean(argument(call, 3)),
        argument(call, 4),
    );
    assert(value_module.is_object(made));
    return made;
}

//
// SubtleCrypto.prototype.importKey: the promise form of
// subtle_import_key_operation.
//
pub fn subtle_import_key_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    return subtle_result(rt, state, call, subtle_import_key_operation);
}

//
// Returns the JWK alg name for a key holder, such as HS256 or A256GCM.
//
pub fn jwk_algorithm_name(rt: *Runtime, holder: Value, byte_length: usize) []const u8 {
    assert(value_module.is_object(holder));
    if (field_is_text(rt, holder, "algorithmName", "HMAC")) {
        const algorithm: core.HashAlgorithm = @enumFromInt(
            @as(u8, @intFromFloat(field_number(rt, holder, "hashAlgorithm"))),
        );
        return switch (algorithm) {
            .sha1 => "HS1",
            .sha384 => "HS384",
            .sha512 => "HS512",
            else => "HS256",
        };
    }
    const bits = byte_length * 8;
    if (field_is_text(rt, holder, "algorithmName", "AES-GCM")) {
        return switch (bits) {
            128 => "A128GCM",
            192 => "A192GCM",
            else => "A256GCM",
        };
    }
    if (field_is_text(rt, holder, "algorithmName", "AES-KW")) {
        return switch (bits) {
            128 => "A128KW",
            192 => "A192KW",
            else => "A256KW",
        };
    }
    if (field_is_text(rt, holder, "algorithmName", "AES-CTR")) {
        return switch (bits) {
            128 => "A128CTR",
            192 => "A192CTR",
            else => "A256CTR",
        };
    }
    return switch (bits) {
        128 => "A128CBC",
        192 => "A192CBC",
        else => "A256CBC",
    };
}

//
// Exports a CryptoKey holder's bytes in the format named, raw as an
// ArrayBuffer or jwk as an object, checking extractable as node does.
//
pub fn export_crypto_key(
    rt: *Runtime,
    state: Value,
    holder: Value,
    format: Value,
) Thrown!Value {
    assert(value_module.is_object(state));
    assert(value_module.is_object(holder));
    if (!field_bool(rt, holder, "extractable")) {
        return throw_dom_exception(rt, state, "InvalidAccessError", "key is not extractable");
    }
    var bytes = copy_view_bytes(rt, field(rt, holder, "bytes")).?;
    defer bytes.deinit(runtime_state.system_allocator(rt));
    if (value_module.is_string(format) and string.equals_latin1(rt, format, "raw")) {
        const made = try array_buffer_from_bytes(rt, bytes.items);
        assert(value_module.is_object(made));
        return made;
    }
    if (value_module.is_string(format) and string.equals_latin1(rt, format, "jwk")) {
        const made = object.create_plain_object(rt);
        const usages = try node_shared.array_copy(rt, field(rt, holder, "usages"));
        node_shared.define_data(rt, made, "key_ops", usages, attribute.default_data);
        node_shared.define_data(rt, made, "ext", true_value, attribute.default_data);
        const alg = jwk_algorithm_name(rt, holder, bytes.items.len);
        node_shared.define_data(rt, made, "alg", text(rt, alg), attribute.default_data);
        node_shared.define_data(rt, made, "kty", text(rt, "oct"), attribute.default_data);
        const encoded = try base64url_text(rt, state, bytes.items);
        node_shared.define_data(rt, made, "k", encoded, attribute.default_data);
        assert(value_module.is_object(made));
        return made;
    }
    if (value_module.is_string(format) and
        (string.equals_latin1(rt, format, "pkcs8") or string.equals_latin1(rt, format, "spki")))
    {
        var message: errors.MessageText = .empty;
        defer message.deinit(runtime_state.system_allocator(rt));
        errors.append_text(rt, &message, "Unable to export ");
        const name = field(rt, holder, "algorithmName");
        var name_bytes = text_bytes(rt, name);
        defer name_bytes.deinit(runtime_state.system_allocator(rt));
        errors.append_text(rt, &message, name_bytes.items);
        errors.append_text(rt, &message, " secret key using ");
        var format_bytes = text_bytes(rt, format);
        defer format_bytes.deinit(runtime_state.system_allocator(rt));
        errors.append_text(rt, &message, format_bytes.items);
        errors.append_text(rt, &message, " format");
        const made = try make_dom_exception_words(
            rt,
            state,
            "NotSupportedError",
            message_value(rt, &message),
        );
        return runtime_state.throw_value(rt, made);
    }
    return throw_coded_error(
        rt,
        "TypeError",
        "ERR_INVALID_ARG_VALUE",
        "Failed to execute 'exportKey' on 'SubtleCrypto': 1st argument is not " ++
            "a valid enum value of type KeyFormat.",
    );
}

//
// subtle.exportKey(format, key): the key bytes in the format named.
//
pub fn subtle_export_key_operation(
    rt: *Runtime,
    state: Value,
    call: *const NativeCall,
) Thrown!Value {
    const holder = (try crypto_key_holder_of(rt, state, argument(call, 1))) orelse {
        return throw_dom_exception(rt, state, "InvalidAccessError", "Key algorithm mismatch");
    };
    const made = try export_crypto_key(rt, state, holder, argument(call, 0));
    assert(made != undefined_value);
    return made;
}

//
// SubtleCrypto.prototype.exportKey: the promise form of
// subtle_export_key_operation.
//
pub fn subtle_export_key_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    return subtle_result(rt, state, call, subtle_export_key_operation);
}

//
// Derives bits from a PBKDF2 or HKDF base key under the algorithm object,
// giving `length_bits` bits in a list the caller frees. A null length gives
// the hash length, as deriveBits with no length does for HKDF.
//
pub fn derive_bits_bytes(
    rt: *Runtime,
    state: Value,
    algorithm_value: Value,
    holder: Value,
    length_bits: ?u32,
) Thrown!std.ArrayList(u8) {
    assert(value_module.is_object(state));
    assert(value_module.is_object(holder));
    const name = (try web_algorithm_name(rt, algorithm_value)) orelse {
        return throw_dom_exception(rt, state, "NotSupportedError", "Unrecognized algorithm name");
    };
    if (!field_is_text(rt, holder, "algorithmName", name)) {
        return throw_dom_exception(rt, state, "InvalidAccessError", "Key algorithm mismatch");
    }
    const hash_value = try optional_property(rt, algorithm_value, "hash");
    const hash_name = (try web_algorithm_name(rt, hash_value)) orelse {
        return throw_dom_exception(rt, state, "NotSupportedError", "Unrecognized algorithm name");
    };
    const hash_algorithm = web_hash_algorithm(hash_name) orelse {
        return throw_dom_exception(rt, state, "NotSupportedError", "Unrecognized algorithm name");
    };
    const bits = length_bits orelse core.hash_digest_length(hash_algorithm) * 8;
    if (bits == 0 or bits % 8 != 0) {
        return throw_dom_exception(rt, state, "OperationError", "Invalid length");
    }
    var key = copy_view_bytes(rt, field(rt, holder, "bytes")).?;
    defer key.deinit(runtime_state.system_allocator(rt));
    const gpa = runtime_state.system_allocator(rt);
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    out.resize(gpa, bits / 8) catch out_of_memory(rt);
    if (std.mem.eql(u8, name, "PBKDF2")) {
        const salt_value = try optional_property(rt, algorithm_value, "salt");
        if (salt_value == undefined_value) {
            return throw_coded_error(
                rt,
                "TypeError",
                "ERR_MISSING_OPTION",
                "Failed to normalize algorithm: passed algorithm cannot be converted " ++
                    "to 'Pbkdf2Params' because 'salt' is required in 'Pbkdf2Params'.",
            );
        }
        var salt = try read_view_argument(rt, state, "salt", salt_value);
        defer salt.deinit(gpa);
        const iterations_value = try optional_property(rt, algorithm_value, "iterations");
        if (!value_module.is_number(iterations_value)) {
            return throw_coded_error(
                rt,
                "TypeError",
                "ERR_MISSING_OPTION",
                "Failed to normalize algorithm: passed algorithm cannot be converted " ++
                    "to 'Pbkdf2Params' because 'iterations' is required in 'Pbkdf2Params'.",
            );
        }
        const iterations = value_module.to_number_unchecked(iterations_value);
        if (iterations == 0) {
            return throw_dom_exception(rt, state, "OperationError", "iterations cannot be zero");
        }
        core.pbkdf2(hash_algorithm, key.items, salt.items, @intFromFloat(iterations), out.items);
        return out;
    }
    assert(std.mem.eql(u8, name, "HKDF"));
    const salt_value = try optional_property(rt, algorithm_value, "salt");
    if (salt_value == undefined_value) {
        return throw_coded_error(
            rt,
            "TypeError",
            "ERR_MISSING_OPTION",
            "Failed to normalize algorithm: passed algorithm cannot be converted " ++
                "to 'HkdfParams' because 'salt' is required in 'HkdfParams'.",
        );
    }
    var salt = try read_view_argument(rt, state, "salt", salt_value);
    defer salt.deinit(gpa);
    const info_value = try optional_property(rt, algorithm_value, "info");
    if (info_value == undefined_value) {
        return throw_coded_error(
            rt,
            "TypeError",
            "ERR_MISSING_OPTION",
            "Failed to normalize algorithm: passed algorithm cannot be converted " ++
                "to 'HkdfParams' because 'info' is required in 'HkdfParams'.",
        );
    }
    var info = try read_view_argument(rt, state, "info", info_value);
    defer info.deinit(gpa);
    core.hkdf(hash_algorithm, key.items, salt.items, info.items, out.items);
    return out;
}

//
// subtle.deriveBits(algorithm, baseKey, length): the derived bits as an
// ArrayBuffer.
//
pub fn subtle_derive_bits_operation(
    rt: *Runtime,
    state: Value,
    call: *const NativeCall,
) Thrown!Value {
    const holder = (try crypto_key_holder_of(rt, state, argument(call, 1))) orelse {
        return throw_dom_exception(rt, state, "InvalidAccessError", "Key algorithm mismatch");
    };
    if (!usages_hold(rt, field(rt, holder, "usages"), "deriveBits")) {
        return throw_dom_exception(rt, state, "InvalidAccessError", "Key algorithm mismatch");
    }
    var length_bits: ?u32 = null;
    if (value_module.is_number(argument(call, 2))) {
        const number = value_module.to_number_unchecked(argument(call, 2));
        if (number < 0 or number > 8192 * 8) {
            return throw_dom_exception(rt, state, "OperationError", "Invalid length");
        }
        length_bits = @intFromFloat(number);
    }
    var out = try derive_bits_bytes(rt, state, argument(call, 0), holder, length_bits);
    defer out.deinit(runtime_state.system_allocator(rt));
    const made = try array_buffer_from_bytes(rt, out.items);
    assert(value_module.is_object(made));
    return made;
}

//
// SubtleCrypto.prototype.deriveBits: the promise form of
// subtle_derive_bits_operation.
//
pub fn subtle_derive_bits_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    return subtle_result(rt, state, call, subtle_derive_bits_operation);
}

//
// subtle.deriveKey(algorithm, baseKey, derivedKeyAlgorithm, extractable,
// usages): the derived bits imported as a key for the derived algorithm.
//
pub fn subtle_derive_key_operation(
    rt: *Runtime,
    state: Value,
    call: *const NativeCall,
) Thrown!Value {
    const holder = (try crypto_key_holder_of(rt, state, argument(call, 1))) orelse {
        return throw_dom_exception(rt, state, "InvalidAccessError", "Key algorithm mismatch");
    };
    if (!usages_hold(rt, field(rt, holder, "usages"), "deriveKey")) {
        return throw_dom_exception(rt, state, "InvalidAccessError", "Key algorithm mismatch");
    }
    const derived_value = argument(call, 2);
    const derived_name = (try web_algorithm_name(rt, derived_value)) orelse {
        return throw_dom_exception(rt, state, "NotSupportedError", "Unrecognized algorithm name");
    };
    var length_bits: ?u32 = null;
    const given_length = try optional_property(rt, derived_value, "length");
    if (value_module.is_number(given_length)) {
        length_bits = @intFromFloat(value_module.to_number_unchecked(given_length));
    } else if (std.mem.eql(u8, derived_name, "HMAC")) {
        const hash_value = try optional_property(rt, derived_value, "hash");
        const hash_name = (try web_algorithm_name(rt, hash_value)) orelse {
            return throw_dom_exception(
                rt,
                state,
                "NotSupportedError",
                "Unrecognized algorithm name",
            );
        };
        const hash_algorithm = web_hash_algorithm(hash_name) orelse {
            return throw_dom_exception(
                rt,
                state,
                "NotSupportedError",
                "Unrecognized algorithm name",
            );
        };
        length_bits = core.hash_block_length(hash_algorithm) * 8;
    }
    var out = try derive_bits_bytes(rt, state, argument(call, 0), holder, length_bits);
    defer out.deinit(runtime_state.system_allocator(rt));
    const made = try import_secret_key(
        rt,
        state,
        derived_value,
        out.items,
        conversions.to_boolean(argument(call, 3)),
        argument(call, 4),
    );
    assert(value_module.is_object(made));
    return made;
}

//
// SubtleCrypto.prototype.deriveKey: the promise form of
// subtle_derive_key_operation.
//
pub fn subtle_derive_key_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    return subtle_result(rt, state, call, subtle_derive_key_operation);
}

//
// Wraps `plain` with an AES-KW key, RFC 3394, giving the wrapped bytes in a
// list the caller frees. The plain length must be a multiple of 8.
//
pub fn aes_key_wrap(
    rt: *Runtime,
    state: Value,
    key: []const u8,
    plain: []const u8,
    wrapping: bool,
) Thrown!std.ArrayList(u8) {
    assert(key.len == 16 or key.len == 24 or key.len == 32);
    const gpa = runtime_state.system_allocator(rt);
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    if (wrapping) {
        assert(plain.len >= 16 and plain.len % 8 == 0);
        out.resize(gpa, plain.len + 8) catch out_of_memory(rt);
        @memset(out.items[0..8], 0xa6);
        @memcpy(out.items[8..], plain);
        const blocks = plain.len / 8;
        var counter: u64 = 1;
        var round: u64 = 0;
        while (round < 6) : (round += 1) {
            var index: u64 = 1;
            while (index <= blocks) : (index += 1) {
                var block: [16]u8 = undefined;
                @memcpy(block[0..8], out.items[0..8]);
                @memcpy(block[8..16], out.items[index * 8 ..][0..8]);
                core.aes_encrypt_block(
                    core.aes_key_bits_from_length(@intCast(key.len)).?,
                    key,
                    &block,
                    &block,
                );
                @memcpy(out.items[0..8], block[0..8]);
                out.items[7] ^= @intCast(counter);
                @memcpy(out.items[index * 8 ..][0..8], block[8..16]);
                counter += 1;
            }
        }
        return out;
    }
    if (plain.len < 24 or plain.len % 8 != 0) {
        return throw_dom_exception(rt, state, "OperationError", "Invalid length");
    }
    out.resize(gpa, plain.len) catch out_of_memory(rt);
    @memcpy(out.items, plain);
    const blocks = plain.len / 8 - 1;
    var counter: u64 = 6 * blocks;
    var round: u64 = 0;
    while (round < 6) : (round += 1) {
        var index: u64 = blocks;
        while (index >= 1) : (index -= 1) {
            var block: [16]u8 = undefined;
            @memcpy(block[0..8], out.items[0..8]);
            block[7] ^= @intCast(counter);
            @memcpy(block[8..16], out.items[index * 8 ..][0..8]);
            core.aes_decrypt_block(
                core.aes_key_bits_from_length(@intCast(key.len)).?,
                key,
                &block,
                &block,
            );
            @memcpy(out.items[0..8], block[0..8]);
            @memcpy(out.items[index * 8 ..][0..8], block[8..16]);
            counter -= 1;
            if (index == 1) {
                break;
            }
        }
    }
    for (out.items[0..8]) |byte| {
        if (byte != 0xa6) {
            return throw_dom_exception(
                rt,
                state,
                "OperationError",
                "The operation failed for an operation-specific reason",
            );
        }
    }
    const plain_bytes = gpa.dupe(u8, out.items[8..]) catch out_of_memory(rt);
    out.deinit(gpa);
    var result: std.ArrayList(u8) = .empty;
    result.appendSlice(gpa, plain_bytes) catch out_of_memory(rt);
    gpa.free(plain_bytes);
    return result;
}

//
// subtle.wrapKey(format, key, wrappingKey, wrapAlgorithm): the exported key
// wrapped with AES-KW or encrypted with AES-GCM, as an ArrayBuffer.
//
pub fn subtle_wrap_key_operation(
    rt: *Runtime,
    state: Value,
    call: *const NativeCall,
) Thrown!Value {
    const holder = (try crypto_key_holder_of(rt, state, argument(call, 1))) orelse {
        return throw_dom_exception(rt, state, "InvalidAccessError", "Key algorithm mismatch");
    };
    const exported = try export_crypto_key(rt, state, holder, argument(call, 0));
    var plain: std.ArrayList(u8) = undefined;
    if (value_module.is_string(argument(call, 0)) and
        string.equals_latin1(rt, argument(call, 0), "jwk"))
    {
        const json = try node_shared.read_global(rt, "JSON");
        const words = try call_method(rt, json, "stringify", &.{exported});
        plain = text_bytes(rt, words);
    } else {
        plain = copy_view_bytes(rt, exported).?;
    }
    defer plain.deinit(runtime_state.system_allocator(rt));
    const wrap_name = (try web_algorithm_name(rt, argument(call, 3))) orelse {
        return throw_dom_exception(rt, state, "NotSupportedError", "Unrecognized algorithm name");
    };
    const wrap_holder = try read_crypto_key(rt, state, argument(call, 2), wrap_name, "wrapKey");
    var wrap_key = copy_view_bytes(rt, field(rt, wrap_holder, "bytes")).?;
    defer wrap_key.deinit(runtime_state.system_allocator(rt));
    var out: std.ArrayList(u8) = undefined;
    if (std.mem.eql(u8, wrap_name, "AES-KW")) {
        out = try aes_key_wrap(rt, state, wrap_key.items, plain.items, true);
    } else {
        out = try run_aes_operation(
            rt,
            state,
            wrap_name,
            argument(call, 3),
            wrap_key.items,
            plain.items,
            true,
        );
    }
    defer out.deinit(runtime_state.system_allocator(rt));
    const made = try array_buffer_from_bytes(rt, out.items);
    assert(value_module.is_object(made));
    return made;
}

//
// SubtleCrypto.prototype.wrapKey: the promise form of
// subtle_wrap_key_operation.
//
pub fn subtle_wrap_key_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    return subtle_result(rt, state, call, subtle_wrap_key_operation);
}

//
// subtle.unwrapKey(format, wrappedKey, unwrappingKey, unwrapAlgorithm,
// unwrappedKeyAlgorithm, extractable, usages): the unwrapped bytes imported
// as a key for the unwrapped algorithm.
//
pub fn subtle_unwrap_key_operation(
    rt: *Runtime,
    state: Value,
    call: *const NativeCall,
) Thrown!Value {
    var wrapped = try read_view_argument(rt, state, "wrappedKey", argument(call, 1));
    defer wrapped.deinit(runtime_state.system_allocator(rt));
    const wrap_name = (try web_algorithm_name(rt, argument(call, 3))) orelse {
        return throw_dom_exception(rt, state, "NotSupportedError", "Unrecognized algorithm name");
    };
    const wrap_holder = try read_crypto_key(rt, state, argument(call, 2), wrap_name, "unwrapKey");
    var wrap_key = copy_view_bytes(rt, field(rt, wrap_holder, "bytes")).?;
    defer wrap_key.deinit(runtime_state.system_allocator(rt));
    var plain: std.ArrayList(u8) = undefined;
    if (std.mem.eql(u8, wrap_name, "AES-KW")) {
        plain = try aes_key_wrap(rt, state, wrap_key.items, wrapped.items, false);
    } else {
        plain = try run_aes_operation(
            rt,
            state,
            wrap_name,
            argument(call, 3),
            wrap_key.items,
            wrapped.items,
            false,
        );
    }
    defer plain.deinit(runtime_state.system_allocator(rt));
    var bytes = plain;
    if (value_module.is_string(argument(call, 0)) and
        string.equals_latin1(rt, argument(call, 0), "jwk"))
    {
        const json = try node_shared.read_global(rt, "JSON");
        const words = string.string_from_latin1(rt, plain.items);
        const parsed = try call_method(rt, json, "parse", &.{words});
        const encoded = try optional_property(rt, parsed, "k");
        if (!value_module.is_string(encoded)) {
            return throw_dom_exception(rt, state, "DataError", "Invalid JWK");
        }
        bytes = try base64url_bytes(rt, state, encoded);
    }
    defer if (bytes.items.ptr != plain.items.ptr) bytes.deinit(runtime_state.system_allocator(rt));
    const made = try import_secret_key(
        rt,
        state,
        argument(call, 4),
        bytes.items,
        conversions.to_boolean(argument(call, 5)),
        argument(call, 6),
    );
    assert(value_module.is_object(made));
    return made;
}

//
// SubtleCrypto.prototype.unwrapKey: the promise form of
// subtle_unwrap_key_operation.
//
pub fn subtle_unwrap_key_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    return subtle_result(rt, state, call, subtle_unwrap_key_operation);
}

//
// The subtle operations jsn does not implement yet, getPublicKey and the
// encapsulation forms: a rejected promise with NotSupportedError.
//
pub fn subtle_not_supported_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    _ = try subtle_holder(rt, state, call);
    const made = try make_dom_exception(
        rt,
        state,
        "NotSupportedError",
        "The operation is not supported in jsn yet",
    );
    return promise_reject_value(rt, made);
}

//
// SubtleCrypto.supports(operation, algorithm, length): whether the
// operation and algorithm are ones jsn implements, as node's static check
// gives for the forms it knows.
//
pub fn subtle_supports_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    _ = state;
    const operation = argument(call, 0);
    if (!value_module.is_string(operation)) {
        return false_value;
    }
    const name = (try web_algorithm_name(rt, argument(call, 1))) orelse return false_value;
    const operations = [_][]const u8{
        "digest", "sign", "verify", "encrypt", "decrypt", "generateKey",
        "deriveKey", "deriveBits", "importKey", "exportKey", "wrapKey",
        "unwrapKey",
    };
    for (operations) |candidate| {
        if (string.equals_latin1(rt, operation, candidate)) {
            _ = name;
            return true_value;
        }
    }
    return false_value;
}

//
// Crypto.prototype.getRandomValues(array): fills an integer TypedArray with
// random bytes and returns it, with node's errors for a float array, a
// DataView, a non-view and a length over 65536 bytes.
//
pub fn get_random_values_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const crypto = try node_shared.state_get(rt, state, "crypto");
    if (call.this != crypto) {
        const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_THIS");
        return node_shared.throw_node_error(rt, constructor, &.{text(rt, "Crypto")});
    }
    return fill_random_values(rt, state, argument(call, 0));
}

//
// Fills an integer TypedArray with random bytes and returns it, shared by
// the Crypto method and the module function, which node gives as separate
// functions with the same behaviour.
//
pub fn fill_random_values(rt: *Runtime, state: Value, given: Value) Thrown!Value {
    assert(value_module.is_object(state));
    if (!value_module.is_object(given)) {
        return throw_coded_error(
            rt,
            "TypeError",
            "ERR_INVALID_ARG_TYPE",
            "Failed to execute 'getRandomValues' on 'Crypto': 1st argument is not " ++
                "an ArrayBufferView.",
        );
    }
    const array_buffer = try node_shared.read_global(rt, "ArrayBuffer");
    const is_view = try call_method(rt, array_buffer, "isView", &.{given});
    if (!conversions.to_boolean(is_view)) {
        return throw_coded_error(
            rt,
            "TypeError",
            "ERR_INVALID_ARG_TYPE",
            "Failed to execute 'getRandomValues' on 'Crypto': 1st argument is not " ++
                "an ArrayBufferView.",
        );
    }
    const constructor = try property(rt, given, "constructor");
    const constructor_name = try property(rt, constructor, "name");
    const float_names = [_][]const u8{ "Float16Array", "Float32Array", "Float64Array", "DataView" };
    for (float_names) |name| {
        if (value_module.is_string(constructor_name) and
            string.equals_latin1(rt, constructor_name, name))
        {
            return throw_dom_exception(
                rt,
                state,
                "TypeMismatchError",
                "The data argument must be an integer-type TypedArray",
            );
        }
    }
    const bytes = node_buffer.bytes_argument(rt, given) catch {
        _ = promise.take_exception(rt);
        return throw_dom_exception(
            rt,
            state,
            "TypeMismatchError",
            "The data argument must be an integer-type TypedArray",
        );
    };
    if (bytes.len > 65536) {
        return throw_dom_exception(
            rt,
            state,
            "QuotaExceededError",
            "The requested length exceeds 65,536 bytes",
        );
    }
    fill_random(rt, bytes);
    assert(value_module.is_object(given));
    return given;
}

//
// crypto.getRandomValues(array): the module form, a separate function from
// the Crypto method with the same behaviour and no this check.
//
pub fn module_get_random_values_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const made = try fill_random_values(rt, state, argument(call, 0));
    assert(value_module.is_object(made));
    return made;
}

//
// Crypto.prototype.randomUUID: a version 4 UUID string, with node's this
// check.
//
pub fn crypto_random_uuid_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const crypto = try node_shared.state_get(rt, state, "crypto");
    if (call.this != crypto) {
        const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_THIS");
        return node_shared.throw_node_error(rt, constructor, &.{text(rt, "Crypto")});
    }
    const made = make_uuid(rt, 4);
    assert(value_module.is_string(made));
    return made;
}

//
// Crypto.prototype.subtle: the SubtleCrypto instance the crypto object
// holds.
//
pub fn crypto_subtle_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const crypto = try node_shared.state_get(rt, state, "crypto");
    if (call.this != crypto) {
        const constructor = try node_shared.state_get(rt, state, "ERR_INVALID_THIS");
        return node_shared.throw_node_error(rt, constructor, &.{text(rt, "Crypto")});
    }
    const made = try node_shared.state_get(rt, state, "subtle");
    assert(value_module.is_object(made));
    return made;
}
//
// One crypto constant: its name and the number or text node gives it.
//
pub const CryptoConstant = struct {
    //
    // The constant's name, such as RSA_PKCS1_PADDING.
    //
    name: []const u8,

    //
    // The constant's number value, when it has one.
    //
    number: f64,

    //
    // The constant's text value, empty when it has a number.
    //
    words: []const u8,
};

//
// The crypto.constants values node gives, in node's order. The OpenSSL
// version number and cipher lists are node's, recorded so a program reading
// them sees the same values; jsn has no OpenSSL.
//
pub const crypto_constants = [_]CryptoConstant{
    .{
        .name = "OPENSSL_VERSION_NUMBER",
        .number = 810549408,
        .words = "",
    },
    .{
        .name = "SSL_OP_ALL",
        .number = 2147485776,
        .words = "",
    },
    .{
        .name = "SSL_OP_ALLOW_NO_DHE_KEX",
        .number = 1024,
        .words = "",
    },
    .{
        .name = "SSL_OP_ALLOW_UNSAFE_LEGACY_RENEGOTIATION",
        .number = 262144,
        .words = "",
    },
    .{
        .name = "SSL_OP_CIPHER_SERVER_PREFERENCE",
        .number = 4194304,
        .words = "",
    },
    .{
        .name = "SSL_OP_CISCO_ANYCONNECT",
        .number = 32768,
        .words = "",
    },
    .{
        .name = "SSL_OP_COOKIE_EXCHANGE",
        .number = 8192,
        .words = "",
    },
    .{
        .name = "SSL_OP_CRYPTOPRO_TLSEXT_BUG",
        .number = 2147483648,
        .words = "",
    },
    .{
        .name = "SSL_OP_DONT_INSERT_EMPTY_FRAGMENTS",
        .number = 2048,
        .words = "",
    },
    .{
        .name = "SSL_OP_LEGACY_SERVER_CONNECT",
        .number = 4,
        .words = "",
    },
    .{
        .name = "SSL_OP_NO_COMPRESSION",
        .number = 131072,
        .words = "",
    },
    .{
        .name = "SSL_OP_NO_ENCRYPT_THEN_MAC",
        .number = 524288,
        .words = "",
    },
    .{
        .name = "SSL_OP_NO_QUERY_MTU",
        .number = 4096,
        .words = "",
    },
    .{
        .name = "SSL_OP_NO_RENEGOTIATION",
        .number = 1073741824,
        .words = "",
    },
    .{
        .name = "SSL_OP_NO_SESSION_RESUMPTION_ON_RENEGOTIATION",
        .number = 65536,
        .words = "",
    },
    .{
        .name = "SSL_OP_NO_SSLv2",
        .number = 0,
        .words = "",
    },
    .{
        .name = "SSL_OP_NO_SSLv3",
        .number = 33554432,
        .words = "",
    },
    .{
        .name = "SSL_OP_NO_TICKET",
        .number = 16384,
        .words = "",
    },
    .{
        .name = "SSL_OP_NO_TLSv1",
        .number = 67108864,
        .words = "",
    },
    .{
        .name = "SSL_OP_NO_TLSv1_1",
        .number = 268435456,
        .words = "",
    },
    .{
        .name = "SSL_OP_NO_TLSv1_2",
        .number = 134217728,
        .words = "",
    },
    .{
        .name = "SSL_OP_NO_TLSv1_3",
        .number = 536870912,
        .words = "",
    },
    .{
        .name = "SSL_OP_PRIORITIZE_CHACHA",
        .number = 2097152,
        .words = "",
    },
    .{
        .name = "SSL_OP_TLS_ROLLBACK_BUG",
        .number = 8388608,
        .words = "",
    },
    .{
        .name = "ENGINE_METHOD_RSA",
        .number = 1,
        .words = "",
    },
    .{
        .name = "ENGINE_METHOD_DSA",
        .number = 2,
        .words = "",
    },
    .{
        .name = "ENGINE_METHOD_DH",
        .number = 4,
        .words = "",
    },
    .{
        .name = "ENGINE_METHOD_RAND",
        .number = 8,
        .words = "",
    },
    .{
        .name = "ENGINE_METHOD_EC",
        .number = 2048,
        .words = "",
    },
    .{
        .name = "ENGINE_METHOD_CIPHERS",
        .number = 64,
        .words = "",
    },
    .{
        .name = "ENGINE_METHOD_DIGESTS",
        .number = 128,
        .words = "",
    },
    .{
        .name = "ENGINE_METHOD_PKEY_METHS",
        .number = 512,
        .words = "",
    },
    .{
        .name = "ENGINE_METHOD_PKEY_ASN1_METHS",
        .number = 1024,
        .words = "",
    },
    .{
        .name = "ENGINE_METHOD_ALL",
        .number = 65535,
        .words = "",
    },
    .{
        .name = "ENGINE_METHOD_NONE",
        .number = 0,
        .words = "",
    },
    .{
        .name = "DH_CHECK_P_NOT_SAFE_PRIME",
        .number = 2,
        .words = "",
    },
    .{
        .name = "DH_CHECK_P_NOT_PRIME",
        .number = 1,
        .words = "",
    },
    .{
        .name = "DH_UNABLE_TO_CHECK_GENERATOR",
        .number = 4,
        .words = "",
    },
    .{
        .name = "DH_NOT_SUITABLE_GENERATOR",
        .number = 8,
        .words = "",
    },
    .{
        .name = "RSA_PKCS1_PADDING",
        .number = 1,
        .words = "",
    },
    .{
        .name = "RSA_SSLV23_PADDING",
        .number = 2,
        .words = "",
    },
    .{
        .name = "RSA_NO_PADDING",
        .number = 3,
        .words = "",
    },
    .{
        .name = "RSA_PKCS1_OAEP_PADDING",
        .number = 4,
        .words = "",
    },
    .{
        .name = "RSA_X931_PADDING",
        .number = 5,
        .words = "",
    },
    .{
        .name = "RSA_PKCS1_PSS_PADDING",
        .number = 6,
        .words = "",
    },
    .{
        .name = "RSA_PSS_SALTLEN_DIGEST",
        .number = -1,
        .words = "",
    },
    .{
        .name = "RSA_PSS_SALTLEN_MAX_SIGN",
        .number = -2,
        .words = "",
    },
    .{
        .name = "RSA_PSS_SALTLEN_AUTO",
        .number = -2,
        .words = "",
    },
    .{
        .name = "defaultCoreCipherList",
        .number = 0,
        .words = "TLS_AES_256_GCM_SHA384:TLS_CHACHA20_POLY1305_SHA256:TLS_AES_" ++
            "128_GCM_SHA256:ECDHE-RSA-AES128-GCM-SHA256:ECDHE-ECDSA-AES12" ++
            "8-GCM-SHA256:ECDHE-RSA-AES256-GCM-SHA384:ECDHE-ECDSA-AES256-" ++
            "GCM-SHA384:DHE-RSA-AES128-GCM-SHA256:ECDHE-RSA-AES128-SHA256" ++
            ":DHE-RSA-AES128-SHA256:ECDHE-RSA-AES256-SHA384:DHE-RSA-AES25" ++
            "6-SHA384:ECDHE-RSA-AES256-SHA256:DHE-RSA-AES256-SHA256:HIGH:" ++
            "!aNULL:!eNULL:!EXPORT:!DES:!RC4:!MD5:!PSK:!SRP:!CAMELLIA",
    },
    .{
        .name = "TLS1_VERSION",
        .number = 769,
        .words = "",
    },
    .{
        .name = "TLS1_1_VERSION",
        .number = 770,
        .words = "",
    },
    .{
        .name = "TLS1_2_VERSION",
        .number = 771,
        .words = "",
    },
    .{
        .name = "TLS1_3_VERSION",
        .number = 772,
        .words = "",
    },
    .{
        .name = "POINT_CONVERSION_COMPRESSED",
        .number = 2,
        .words = "",
    },
    .{
        .name = "POINT_CONVERSION_UNCOMPRESSED",
        .number = 4,
        .words = "",
    },
    .{
        .name = "POINT_CONVERSION_HYBRID",
        .number = 6,
        .words = "",
    },
    .{
        .name = "defaultCipherList",
        .number = 0,
        .words = "TLS_AES_256_GCM_SHA384:TLS_CHACHA20_POLY1305_SHA256:TLS_AES_" ++
            "128_GCM_SHA256:ECDHE-RSA-AES128-GCM-SHA256:ECDHE-ECDSA-AES12" ++
            "8-GCM-SHA256:ECDHE-RSA-AES256-GCM-SHA384:ECDHE-ECDSA-AES256-" ++
            "GCM-SHA384:DHE-RSA-AES128-GCM-SHA256:ECDHE-RSA-AES128-SHA256" ++
            ":DHE-RSA-AES128-SHA256:ECDHE-RSA-AES256-SHA384:DHE-RSA-AES25" ++
            "6-SHA384:ECDHE-RSA-AES256-SHA256:DHE-RSA-AES256-SHA256:HIGH:" ++
            "!aNULL:!eNULL:!EXPORT:!DES:!RC4:!MD5:!PSK:!SRP:!CAMELLIA",
    },
};

//
// Makes the crypto.constants object: a null-prototype object holding the
// constants in node's order, with defaultCipherList as an accessor giving
// the core list, as node defines it.
//
pub fn make_constants(rt: *Runtime, state: Value) Value {
    assert(value_module.is_object(state));
    const made = object.create_object(rt, null_value);
    for (crypto_constants) |constant| {
        if (std.mem.eql(u8, constant.name, "defaultCipherList")) {
            continue;
        }
        var value: Value = undefined;
        if (constant.words.len > 0) {
            value = text(rt, constant.words);
        } else {
            value = value_module.from_number(constant.number);
        }
        node_shared.define_data(rt, made, constant.name, value, attribute.default_data);
    }
    const getter = make_closure(rt, constants_cipher_list_body, "get defaultCipherList", 0, state);
    const setter = make_closure(
        rt,
        constants_cipher_list_set_body,
        "set defaultCipherList",
        1,
        state,
    );
    object.define_accessor_with_attributes(
        rt,
        made,
        define.key_of(rt, "defaultCipherList"),
        getter,
        setter,
        attribute.enumerable | attribute.configurable,
    );
    assert(value_module.is_object(made));
    return made;
}

//
// The defaultCipherList getter: the core cipher list, which jsn does not
// change.
//
pub fn constants_cipher_list_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = state_of(call);
    for (crypto_constants) |constant| {
        if (std.mem.eql(u8, constant.name, "defaultCoreCipherList")) {
            const made = text(rt, constant.words);
            assert(value_module.is_string(made));
            return made;
        }
    }
    unreachable;
}

//
// The defaultCipherList setter: accepts and discards the value, as jsn has
// no cipher list to change.
//
pub fn constants_cipher_list_set_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = rt;
    _ = state_of(call);
    _ = argument(call, 0);
    return undefined_value;
}

//
// crypto.getFips(): zero, as jsn has no FIPS provider.
//
pub fn get_fips_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = rt;
    _ = state_of(call);
    const made = value_module.from_number(0);
    assert(value_module.is_number(made));
    return made;
}

//
// crypto.setFips(value): accepts and discards the value, as jsn has no FIPS
// provider to switch.
//
pub fn set_fips_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = rt;
    _ = state_of(call);
    _ = argument(call, 0);
    return undefined_value;
}

//
// crypto.secureHeapUsed(): the secure heap reading node gives when no
// secure heap is in use.
//
pub fn secure_heap_used_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = state_of(call);
    const made = object.create_plain_object(rt);
    node_shared.define_data(rt, made, "total", value_module.from_number(0), attribute.default_data);
    node_shared.define_data(rt, made, "used", value_module.from_number(0), attribute.default_data);
    node_shared.define_data(rt, made, "utilization", null_value, attribute.default_data);
    node_shared.define_data(rt, made, "min", value_module.from_number(2), attribute.default_data);
    assert(value_module.is_object(made));
    return made;
}

//
// crypto.setEngine(id, flags): node's error for an engine jsn does not
// have, which is every engine but the dynamic one node accepts.
//
pub fn set_engine_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const given = argument(call, 0);
    if (!value_module.is_string(given)) {
        return throw_invalid_arg_type(rt, state, "id", text(rt, "string"), given);
    }
    if (string.equals_latin1(rt, given, "dynamic")) {
        return undefined_value;
    }
    var name = text_bytes(rt, given);
    defer name.deinit(runtime_state.system_allocator(rt));
    var message: errors.MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    errors.append_text(rt, &message, "Engine \"");
    errors.append_text(rt, &message, name.items);
    errors.append_text(rt, &message, "\" was not found");
    const made = try make_coded_error(rt, "Error", "ERR_CRYPTO_ENGINE_UNKNOWN", "Engine not found");
    try set_property(rt, made, "message", message_value(rt, &message));
    return runtime_state.throw_value(rt, made);
}

//
// The body of a crypto function jsn does not implement yet: throws
// ERR_NOT_IMPLEMENTED naming the function, which its second slot holds.
//
pub fn not_implemented_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = state_of(call);
    const name = define.slots_of(call.callee)[1];
    assert(value_module.is_string(name));
    var name_bytes = text_bytes(rt, name);
    defer name_bytes.deinit(runtime_state.system_allocator(rt));
    return throw_not_implemented(rt, name_bytes.items);
}

//
// Makes a function jsn does not implement yet, with node's name and length,
// holding the shared state and its name in its slots.
//
pub fn make_not_implemented(
    rt: *Runtime,
    state: Value,
    name: []const u8,
    function_name: []const u8,
    length: u32,
) Value {
    assert(name.len > 0);
    assert(value_module.is_object(state));
    const made = define.create_function(
        rt,
        not_implemented_body,
        text(rt, function_name),
        length,
    );
    define.slots_of(made)[0] = state;
    define.slots_of(made)[1] = text(rt, name);
    assert(value_module.is_object(made));
    return made;
}

//
// Makes a class jsn does not implement yet, with node's name, length,
// prototype methods and parent, whose constructor and methods throw
// ERR_NOT_IMPLEMENTED. Certificate is the exception node constructs without
// error, which `constructible` records.
//
pub fn make_unimplemented_class(
    rt: *Runtime,
    state: Value,
    name: []const u8,
    length: u32,
    parent: Value,
    methods: []const []const u8,
    constructible: bool,
) Thrown!Value {
    assert(name.len > 0);
    assert(value_module.is_object(state));
    var prototype: Value = undefined;
    if (value_module.is_object(parent)) {
        const parent_prototype = try property(rt, parent, "prototype");
        prototype = object.create_object(rt, parent_prototype);
    } else {
        const object_prototype = runtime_state.intrinsic(rt, .object_prototype);
        prototype = object.create_object(rt, object_prototype);
    }
    var class_parent: Value = 0;
    if (value_module.is_object(parent)) {
        class_parent = parent;
    }
    const constructor = blk: {
        if (constructible) {
            break :blk node_shared.create_class(
                rt,
                certificate_constructor_body,
                name,
                length,
                prototype,
                class_parent,
                state,
            );
        }
        break :blk node_shared.create_class(
            rt,
            not_implemented_body,
            name,
            length,
            prototype,
            class_parent,
            state,
        );
    };
    define.slots_of(constructor)[1] = text(rt, name);
    for (methods) |method| {
        define_unimplemented_method(rt, state, prototype, method);
    }
    assert(value_module.is_object(constructor));
    return constructor;
}

//
// Defines a prototype method jsn does not implement yet on `prototype`.
//
pub fn define_unimplemented_method(
    rt: *Runtime,
    state: Value,
    prototype: Value,
    name: []const u8,
) void {
    assert(name.len > 0);
    assert(value_module.is_object(prototype));
    const made = make_not_implemented(rt, state, name, name, 1);
    object.define_property_with_attributes(
        rt,
        prototype,
        define.key_of(rt, name),
        made,
        attribute.writable | attribute.configurable,
    );
}

//
// The Certificate constructor: an empty instance, as node's gives. Its
// methods are not implemented yet.
//
pub fn certificate_constructor_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const constructor = try node_shared.state_get(rt, state, "Certificate");
    const prototype = try property(rt, constructor, "prototype");
    const made = object.create_object(rt, prototype);
    assert(value_module.is_object(made));
    return made;
}

//
// Defines a module function on the crypto object: a plain function as node's
// are, holding the shared state in its first slot, enumerable as node's
// module properties are. Returns the function. Its code is kept only when the
// program or kept runtime code names it by `name` (define_module_function_of_names).
//
pub inline fn define_module_function(
    rt: *Runtime,
    target: Value,
    state: Value,
    comptime name: []const u8,
    comptime body: define.NativeBody,
    comptime function_name: []const u8,
    length: u32,
) Value {
    return define_module_function_of_names(rt, target, state, name, &.{name}, body, function_name, length);
}

//
// define_module_function for a function the module object holds under more than one name, as
// it holds createDiffieHellmanGroup under getDiffieHellman too: its code is kept when
// something names it by any of `names` (node_shared.make_kept_function, docs/tree-shaking.md).
// Defining it names nothing, so `name` is a label here.
//
pub inline fn define_module_function_of_names(
    rt: *Runtime,
    target: Value,
    state: Value,
    comptime name: []const u8,
    comptime names: []const []const u8,
    comptime body: define.NativeBody,
    comptime function_name: []const u8,
    length: u32,
) Value {
    comptime assert(name.len > 0);
    assert(value_module.is_object(target));
    const made = node_shared.make_kept_function(rt, function_name, names, body, length, state, @src());
    node_shared.define_data(rt, target, runtime_state.label(name), made, attribute.default_data);
    assert(value_module.is_object(made));
    return made;
}

//
// Defines a function jsn does not implement yet on the crypto object, with
// node's name and length.
//
pub fn define_unimplemented_function(
    rt: *Runtime,
    target: Value,
    state: Value,
    name: []const u8,
    function_name: []const u8,
    length: u32,
) void {
    assert(name.len > 0);
    assert(value_module.is_object(target));
    const made = make_not_implemented(rt, state, name, function_name, length);
    node_shared.define_data(rt, target, name, made, attribute.default_data);
}

//
// Makes a class over a parent class, with the shared state in its
// constructor's first slot, and returns the constructor and prototype
// through the state under `name` and `name` with Prototype after it.
//
pub fn make_class(
    rt: *Runtime,
    state: Value,
    name: []const u8,
    comptime body: define.NativeBody,
    constructor_name: []const u8,
    length: u32,
    parent: Value,
) Thrown!Value {
    assert(name.len > 0);
    assert(value_module.is_object(state));
    var prototype: Value = undefined;
    if (value_module.is_object(parent)) {
        const parent_prototype = try property(rt, parent, "prototype");
        prototype = object.create_object(rt, parent_prototype);
    } else {
        const object_prototype = runtime_state.intrinsic(rt, .object_prototype);
        prototype = object.create_object(rt, object_prototype);
    }
    var class_parent: Value = 0;
    if (value_module.is_object(parent)) {
        class_parent = parent;
    }
    const constructor = node_shared.create_class(
        rt,
        body,
        constructor_name,
        length,
        prototype,
        class_parent,
        state,
    );
    node_shared.state_set(rt, state, name, constructor);
    assert(value_module.is_object(constructor));
    return constructor;
}

//
// Creates the shared crypto state from the dependency exports the globals
// module read: the error constructors and DOMException, with the WeakMaps
// instance state lives in and the brand symbols util.types reads. Buffer,
// the stream classes and process join the state when node:crypto evaluates,
// because the globals module must stay light: node:util holds every global
// module, and node:buffer reaches node:util, so a globals module reading
// node:buffer would read a module still evaluating.
//
pub fn create_crypto_state(rt: *Runtime, index: u64) Thrown!Value {
    const state = node_shared.make_state(rt);
    const error_names = [_][]const u8{
        "ERR_INVALID_ARG_TYPE", "ERR_OUT_OF_RANGE", "ERR_INVALID_ARG_VALUE",
        "ERR_INVALID_THIS", "ERR_ILLEGAL_CONSTRUCTOR", "ERR_MISSING_ARGS",
    };
    for (error_names) |name| {
        const constructor = try node_modules.dependency_export(rt, index, 0, name);
        assert(object.is_callable(constructor));
        node_shared.state_set(rt, state, name, constructor);
    }
    const dom_exception = try node_modules.dependency_export(rt, index, 1, "DOMException");
    node_shared.state_set(rt, state, "DOMException", dom_exception);
    node_shared.state_set(rt, state, "hashHolders", try node_shared.make_weak_map(rt));
    node_shared.state_set(rt, state, "cipherHolders", try node_shared.make_weak_map(rt));
    node_shared.state_set(rt, state, "keyHolders", try node_shared.make_weak_map(rt));
    node_shared.state_set(rt, state, "cryptoKeyHolders", try node_shared.make_weak_map(rt));
    const symbol_global = try node_shared.read_global(rt, "Symbol");
    const key_brand = try call_method(rt, symbol_global, "for", &.{text(rt, "jsn.keyObject")});
    node_shared.state_set(rt, state, "keyObjectBrand", key_brand);
    const crypto_brand = try call_method(rt, symbol_global, "for", &.{text(rt, "jsn.cryptoKey")});
    node_shared.state_set(rt, state, "cryptoKeyBrand", crypto_brand);
    rt.key_parts_hook = node_shared.make_plain_function(rt, key_parts_body, "keyParts", 1, state);
    assert(value_module.is_object(state));
    return state;
}

//
// Makes the classes and instances the crypto state holds: Hash, Hmac,
// Cipheriv, Decipheriv, KeyObject and its secret subclass, Crypto,
// SubtleCrypto and CryptoKey with the crypto and subtle instances, and the
// classes jsn does not implement yet.
//
pub fn create_crypto_classes(rt: *Runtime, state: Value) Thrown!void {
    assert(value_module.is_object(state));

    const key_class = try make_class(
        rt,
        state,
        "KeyObject",
        key_object_constructor_body,
        "KeyObject",
        2,
        undefined_value,
    );
    const key_prototype = try property(rt, key_class, "prototype");
    node_shared.define_accessor_on(rt, key_prototype, "type", key_type_body, null, state, false);
    node_shared.define_kept_method(rt, key_prototype, "toCryptoKey", key_to_crypto_key_body, 3, state, false, @src());
    node_shared.define_kept_method(rt, key_prototype, "equals", key_equals_body, 1, state, false, @src());
    node_shared.define_tag(rt, key_prototype, "KeyObject");
    _ = node_shared.define_static_method(rt, key_class, "from", key_object_from_body, 1, state);
    const secret_class = try make_class(
        rt,
        state,
        "SecretKeyObject",
        key_object_constructor_body,
        "SecretKeyObject",
        2,
        key_class,
    );
    const secret_prototype = try property(rt, secret_class, "prototype");
    node_shared.define_accessor_on(
        rt,
        secret_prototype,
        "symmetricKeySize",
        key_symmetric_size_body,
        null,
        state,
        false,
    );
    node_shared.define_kept_method(rt, secret_prototype, "export", key_export_body, 1, state, false, @src());

    const crypto_key_class = try make_class(
        rt,
        state,
        "CryptoKey",
        illegal_constructor_body,
        "CryptoKey",
        0,
        undefined_value,
    );
    const crypto_key_prototype = try property(rt, crypto_key_class, "prototype");
    node_shared.define_accessor_on(
        rt,
        crypto_key_prototype,
        "type",
        crypto_key_type_body,
        null,
        state,
        true,
    );
    node_shared.define_accessor_on(
        rt,
        crypto_key_prototype,
        "extractable",
        crypto_key_extractable_body,
        null,
        state,
        true,
    );
    node_shared.define_accessor_on(
        rt,
        crypto_key_prototype,
        "algorithm",
        crypto_key_algorithm_body,
        null,
        state,
        true,
    );
    node_shared.define_accessor_on(
        rt,
        crypto_key_prototype,
        "usages",
        crypto_key_usages_body,
        null,
        state,
        true,
    );
    node_shared.define_tag(rt, crypto_key_prototype, "CryptoKey");

    const subtle_class = try make_class(
        rt,
        state,
        "SubtleCrypto",
        illegal_constructor_body,
        "SubtleCrypto",
        0,
        undefined_value,
    );
    const subtle_prototype = try property(rt, subtle_class, "prototype");
    node_shared.define_kept_method(rt, subtle_prototype, "encrypt", subtle_encrypt_body, 3, state, true, @src());
    node_shared.define_kept_method(rt, subtle_prototype, "decrypt", subtle_decrypt_body, 3, state, true, @src());
    node_shared.define_kept_method(rt, subtle_prototype, "sign", subtle_sign_body, 3, state, true, @src());
    node_shared.define_kept_method(rt, subtle_prototype, "verify", subtle_verify_body, 4, state, true, @src());
    node_shared.define_kept_method(rt, subtle_prototype, "digest", subtle_digest_body, 2, state, true, @src());
    node_shared.define_kept_method(rt, subtle_prototype, "generateKey", subtle_generate_key_body, 3, state, true, @src());
    node_shared.define_kept_method(rt, subtle_prototype, "deriveKey", subtle_derive_key_body, 5, state, true, @src());
    node_shared.define_kept_method(rt, subtle_prototype, "deriveBits", subtle_derive_bits_body, 2, state, true, @src());
    node_shared.define_kept_method(rt, subtle_prototype, "importKey", subtle_import_key_body, 5, state, true, @src());
    node_shared.define_kept_method(rt, subtle_prototype, "exportKey", subtle_export_key_body, 2, state, true, @src());
    node_shared.define_kept_method(rt, subtle_prototype, "wrapKey", subtle_wrap_key_body, 4, state, true, @src());
    node_shared.define_kept_method(rt, subtle_prototype, "unwrapKey", subtle_unwrap_key_body, 7, state, true, @src());
    node_shared.define_kept_method(rt, subtle_prototype, "getPublicKey", subtle_not_supported_body, 2, state, true, @src());
    node_shared.define_kept_method(rt, subtle_prototype, "encapsulateBits", subtle_not_supported_body, 2, state, true, @src());
    node_shared.define_kept_method(rt, subtle_prototype, "encapsulateKey", subtle_not_supported_body, 5, state, true, @src());
    node_shared.define_kept_method(rt, subtle_prototype, "decapsulateBits", subtle_not_supported_body, 3, state, true, @src());
    node_shared.define_kept_method(rt, subtle_prototype, "decapsulateKey", subtle_not_supported_body, 6, state, true, @src());
    node_shared.define_tag(rt, subtle_prototype, "SubtleCrypto");
    _ = node_shared.define_static_method(
        rt,
        subtle_class,
        "supports",
        subtle_supports_body,
        2,
        state,
    );
    const subtle = object.create_object(rt, subtle_prototype);
    node_shared.state_set(rt, state, "subtle", subtle);

    const crypto_class = try make_class(
        rt,
        state,
        "Crypto",
        illegal_constructor_body,
        "Crypto",
        0,
        undefined_value,
    );
    const crypto_prototype = try property(rt, crypto_class, "prototype");
    node_shared.define_accessor_on(
        rt,
        crypto_prototype,
        "subtle",
        crypto_subtle_body,
        null,
        state,
        true,
    );
    node_shared.define_kept_method(rt, crypto_prototype, "getRandomValues", get_random_values_body, 1, state, true, @src());
    node_shared.define_kept_method(rt, crypto_prototype, "randomUUID", crypto_random_uuid_body, 0, state, true, @src());
    node_shared.define_tag(rt, crypto_prototype, "Crypto");
    const crypto = object.create_object(rt, crypto_prototype);
    node_shared.state_set(rt, state, "crypto", crypto);

    const certificate = try make_unimplemented_class(
        rt,
        state,
        "Certificate",
        0,
        undefined_value,
        &.{ "verifySpkac", "exportPublicKey", "exportChallenge" },
        true,
    );
    node_shared.state_set(rt, state, "Certificate", certificate);
    for ([_][]const u8{ "exportChallenge", "exportPublicKey", "verifySpkac" }) |method| {
        const made = make_not_implemented(rt, state, method, method, 1);
        node_shared.define_data(rt, certificate, method, made, attribute.default_data);
    }
    try crypto_dh.install(rt, state);
    try crypto_ecdh.install(rt, state);
    node_shared.state_set(
        rt,
        state,
        "X509Certificate",
        try make_unimplemented_class(rt, state, "X509Certificate", 1, undefined_value, &.{
            "subject", "subjectAltName", "issuer", "issuerCertificate", "infoAccess", "validFrom",
            "validTo", "validFromDate", "validToDate", "fingerprint", "fingerprint256",
            "fingerprint512", "keyUsage", "serialNumber", "signatureAlgorithm",
            "signatureAlgorithmOid", "version", "subjectName", "issuerName", "extensions", "tbs",
            "signature", "raw", "publicKey", "toString", "toJSON", "ca", "checkHost", "checkEmail",
            "checkIP", "checkIssued", "checkPrivateKey", "verify", "toLegacyObject",
        }, false),
    );
    assert(value_module.is_object(crypto));
}

//
// Hash.prototype._transform and Hmac.prototype._transform: the stream write
// path, feeding the chunk as the closure form does. The holder comes from
// the instance, since a prototype method holds only the shared state.
//
pub fn hash_transform_method_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const holder = try holder_of(rt, state, "hashHolders", call.this, "Hash");
    const callback = argument(call, 2);
    var data = read_data(rt, state, "data", argument(call, 0), argument(call, 1)) catch {
        const thrown = promise.take_exception(rt);
        if (is_function(callback)) {
            _ = try call_value(rt, callback, call.this, &.{thrown});
        }
        return undefined_value;
    };
    defer data.deinit(runtime_state.system_allocator(rt));
    if (!field_bool(rt, holder, "finalized")) {
        hash_feed(rt, holder, data.items);
    }
    if (is_function(callback)) {
        _ = try call_value(rt, callback, call.this, &.{});
    }
    assert(value_module.is_object(holder));
    return undefined_value;
}

//
// Hash.prototype._flush and Hmac.prototype._flush: pushes the digest and
// calls back, unless digest() already took it.
//
pub fn hash_flush_method_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const holder = try holder_of(rt, state, "hashHolders", call.this, "Hash");
    const callback = argument(call, 0);
    if (!field_bool(rt, holder, "finalized")) {
        const digest = try hash_take_digest(rt, state, holder);
        _ = try call_method(rt, call.this, "push", &.{digest});
    }
    if (is_function(callback)) {
        _ = try call_value(rt, callback, call.this, &.{});
    }
    assert(value_module.is_object(holder));
    return undefined_value;
}

//
// Cipheriv.prototype._transform and Decipheriv.prototype._transform: the
// stream write path for a cipher instance.
//
pub fn cipher_transform_method_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const holder = try holder_of(rt, state, "cipherHolders", call.this, "Cipheriv");
    const callback = argument(call, 2);
    var data = read_data(rt, state, "data", argument(call, 0), argument(call, 1)) catch {
        const thrown = promise.take_exception(rt);
        if (is_function(callback)) {
            _ = try call_value(rt, callback, call.this, &.{thrown});
        }
        return undefined_value;
    };
    defer data.deinit(runtime_state.system_allocator(rt));
    const out = cipher_run_update(rt, holder, data.items) catch {
        const thrown = promise.take_exception(rt);
        if (is_function(callback)) {
            _ = try call_value(rt, callback, call.this, &.{thrown});
        }
        return undefined_value;
    };
    defer runtime_state.system_allocator(rt).free(out);
    if (out.len > 0) {
        const made = try buffer_from_bytes(rt, state, out);
        _ = try call_method(rt, call.this, "push", &.{made});
    }
    if (is_function(callback)) {
        _ = try call_value(rt, callback, call.this, &.{});
    }
    assert(value_module.is_object(holder));
    return undefined_value;
}

//
// Cipheriv.prototype._flush and Decipheriv.prototype._flush: finishes the
// cipher and pushes the last output, or calls back with the error.
//
pub fn cipher_flush_method_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = state_of(call);
    const holder = try holder_of(rt, state, "cipherHolders", call.this, "Cipheriv");
    const callback = argument(call, 0);
    if (!field_bool(rt, holder, "finalized")) {
        const out = cipher_run_final(rt, holder) catch {
            const thrown = promise.take_exception(rt);
            if (is_function(callback)) {
                _ = try call_value(rt, callback, call.this, &.{thrown});
            }
            return undefined_value;
        };
        defer runtime_state.system_allocator(rt).free(out);
        if (out.len > 0) {
            const made = try buffer_from_bytes(rt, state, out);
            _ = try call_method(rt, call.this, "push", &.{made});
        }
    }
    if (is_function(callback)) {
        _ = try call_value(rt, callback, call.this, &.{});
    }
    assert(value_module.is_object(holder));
    return undefined_value;
}

//
// Makes the classes that extend stream classes: Hash, Hmac, Cipheriv and
// Decipheriv over Transform, and Sign and Verify over Writable. node:crypto
// evaluation calls this once Buffer, the stream classes and process are in
// the state; the globals module does not, as its comment explains.
//
pub fn create_stream_classes(rt: *Runtime, state: Value) Thrown!void {
    assert(value_module.is_object(state));
    const transform = try node_shared.state_get(rt, state, "Transform");
    const writable = try node_shared.state_get(rt, state, "Writable");
    assert(object.is_callable(transform));
    assert(object.is_callable(writable));
    const hash_class = try make_class(
        rt,
        state,
        "Hash",
        hash_constructor_body,
        "deprecated",
        2,
        transform,
    );
    const hash_prototype = try property(rt, hash_class, "prototype");
    node_shared.define_kept_method(rt, hash_prototype, "copy", hash_copy_body, 1, state, false, @src());
    node_shared.define_kept_method(rt, hash_prototype, "_transform", hash_transform_method_body, 3, state, false, @src());
    node_shared.define_kept_method(rt, hash_prototype, "_flush", hash_flush_method_body, 1, state, false, @src());
    node_shared.define_kept_method(rt, hash_prototype, "update", hash_update_body, 2, state, false, @src());
    node_shared.define_kept_method(rt, hash_prototype, "digest", hash_digest_body, 1, state, false, @src());

    const hmac_class = try make_class(
        rt,
        state,
        "Hmac",
        hmac_constructor_body,
        "deprecated",
        3,
        transform,
    );
    const hmac_prototype = try property(rt, hmac_class, "prototype");
    node_shared.define_kept_method(rt, hmac_prototype, "update", hash_update_body, 2, state, false, @src());
    node_shared.define_kept_method(rt, hmac_prototype, "digest", hmac_digest_body, 1, state, false, @src());
    node_shared.define_kept_method(rt, hmac_prototype, "_flush", hash_flush_method_body, 1, state, false, @src());
    node_shared.define_kept_method(rt, hmac_prototype, "_transform", hash_transform_method_body, 3, state, false, @src());

    const cipher_class = try make_class(
        rt,
        state,
        "Cipheriv",
        create_cipheriv_body,
        "Cipheriv",
        4,
        transform,
    );
    const cipher_prototype = try property(rt, cipher_class, "prototype");
    node_shared.define_kept_method(rt, cipher_prototype, "_transform", cipher_transform_method_body, 3, state, false, @src());
    node_shared.define_kept_method(rt, cipher_prototype, "_flush", cipher_flush_method_body, 1, state, false, @src());
    node_shared.define_kept_method(rt, cipher_prototype, "update", cipher_update_body, 3, state, false, @src());
    node_shared.define_kept_method(rt, cipher_prototype, "final", cipher_final_body, 1, state, false, @src());
    node_shared.define_kept_method(rt, cipher_prototype, "setAutoPadding", cipher_set_auto_padding_body, 1, state, false, @src());
    node_shared.define_kept_method(rt, cipher_prototype, "getAuthTag", cipher_get_auth_tag_body, 0, state, false, @src());
    node_shared.define_kept_method(rt, cipher_prototype, "setAAD", cipher_set_aad_body, 2, state, false, @src());

    const decipher_class = try make_class(
        rt,
        state,
        "Decipheriv",
        create_decipheriv_body,
        "Decipheriv",
        4,
        transform,
    );
    const decipher_prototype = try property(rt, decipher_class, "prototype");
    node_shared.define_kept_method(rt, decipher_prototype, "_transform", cipher_transform_method_body, 3, state, false, @src());
    node_shared.define_kept_method(rt, decipher_prototype, "_flush", cipher_flush_method_body, 1, state, false, @src());
    node_shared.define_kept_method(rt, decipher_prototype, "update", cipher_update_body, 3, state, false, @src());
    node_shared.define_kept_method(rt, decipher_prototype, "final", cipher_final_body, 1, state, false, @src());
    node_shared.define_kept_method(rt, decipher_prototype, "setAutoPadding", cipher_set_auto_padding_body, 1, state, false, @src());
    node_shared.define_kept_method(rt, decipher_prototype, "setAuthTag", cipher_set_auth_tag_body, 1, state, false, @src());
    node_shared.define_kept_method(rt, decipher_prototype, "setAAD", cipher_set_aad_body, 2, state, false, @src());

    node_shared.state_set(
        rt,
        state,
        "Sign",
        try make_unimplemented_class(rt, state, "Sign", 2, writable, &.{
            "_write", "update", "sign",
        }, false),
    );
    node_shared.state_set(
        rt,
        state,
        "Verify",
        try make_unimplemented_class(rt, state, "Verify", 2, writable, &.{
            "_write", "update", "verify",
        }, false),
    );
    assert(value_module.is_object(transform));
}

//
// Evaluates node:internal/globals/crypto: creates the shared state and
// classes, defines the crypto, Crypto, SubtleCrypto and CryptoKey globals,
// and fills the module exports, including the shared state node:crypto
// reads.
//
pub fn evaluate_crypto_globals(rt: *Runtime, index: u64) Thrown!void {
    const state = try create_crypto_state(rt, index);
    try create_crypto_classes(rt, state);
    const crypto = try node_shared.state_get(rt, state, "crypto");
    node_shared.define_global(rt, "crypto", crypto, true);
    node_shared.define_global(rt, "Crypto", try node_shared.state_get(rt, state, "Crypto"), false);
    node_shared.define_global(
        rt,
        "SubtleCrypto",
        try node_shared.state_get(rt, state, "SubtleCrypto"),
        false,
    );
    node_shared.define_global(
        rt,
        "CryptoKey",
        try node_shared.state_get(rt, state, "CryptoKey"),
        false,
    );
    try node_modules.set_export(rt, index, "default", crypto);
    try node_modules.set_export(
        rt,
        index,
        "Crypto",
        try node_shared.state_get(rt, state, "Crypto"),
    );
    try node_modules.set_export(
        rt,
        index,
        "SubtleCrypto",
        try node_shared.state_get(rt, state, "SubtleCrypto"),
    );
    try node_modules.set_export(
        rt,
        index,
        "CryptoKey",
        try node_shared.state_get(rt, state, "CryptoKey"),
    );
    try node_modules.set_export(rt, index, "sharedState", state);
    assert(value_module.is_object(crypto));
}

//
// Evaluates node:crypto: the module object holding every function and class
// in node's order, over the shared state the globals module made, as the
// default export with each property a named export. The webcrypto, subtle
// and getRandomValues properties are getters, as node's are.
//
pub fn evaluate_crypto(rt: *Runtime, index: u64) Thrown!void {
    const state = try node_modules.dependency_export(rt, index, 0, "sharedState");
    assert(value_module.is_object(state));
    const buffer = try node_modules.dependency_export(rt, index, 1, "Buffer");
    node_shared.state_set(rt, state, "Buffer", buffer);
    const transform = try node_modules.dependency_export(rt, index, 2, "Transform");
    node_shared.state_set(rt, state, "Transform", transform);
    const writable = try node_modules.dependency_export(rt, index, 2, "Writable");
    node_shared.state_set(rt, state, "Writable", writable);
    const process = try node_modules.dependency_export(rt, index, 3, "default");
    node_shared.state_set(rt, state, "process", process);
    try create_stream_classes(rt, state);
    const made = object.create_plain_object(rt);
    _ = define_module_function(rt, made, state, "argon2", crypto_argon2.argon2_body, "argon2", 3);
    _ = define_module_function(rt, made, state, "argon2Sync", crypto_argon2.argon2_sync_body, "argon2Sync", 2);
    _ = define_module_function(rt, made, state, "checkPrime", crypto_prime.check_prime_body, "checkPrime", 1);
    _ = define_module_function(rt, made, state, "checkPrimeSync", crypto_prime.check_prime_sync_body, "checkPrimeSync", 1);
    _ = define_module_function(
        rt,
        made,
        state,
        "createCipheriv",
        create_cipheriv_body,
        "createCipheriv",
        4,
    );
    _ = define_module_function(
        rt,
        made,
        state,
        "createDecipheriv",
        create_decipheriv_body,
        "createDecipheriv",
        4,
    );
    _ = define_module_function(rt, made, state, "createDiffieHellman", crypto_dh.create_diffie_hellman_body, "createDiffieHellman", 4);
    const create_group = define_module_function_of_names(
        rt,
        made,
        state,
        "createDiffieHellmanGroup",
        &.{ "createDiffieHellmanGroup", "getDiffieHellman" },
        crypto_dh.create_diffie_hellman_group_body,
        "createDiffieHellmanGroup",
        1,
    );
    _ = define_module_function(rt, made, state, "createECDH", crypto_ecdh.create_ecdh_body, "createECDH", 1);
    _ = define_module_function(rt, made, state, "createHash", create_hash_body, "createHash", 2);
    _ = define_module_function(rt, made, state, "createHmac", create_hmac_body, "createHmac", 3);
    define_unimplemented_function(rt, made, state, "createMac", "createMac", 3);
    define_unimplemented_function(rt, made, state, "createPrivateKey", "createPrivateKey", 1);
    define_unimplemented_function(rt, made, state, "createPublicKey", "createPublicKey", 1);
    _ = define_module_function(
        rt,
        made,
        state,
        "createSecretKey",
        create_secret_key_body,
        "createSecretKey",
        2,
    );
    define_unimplemented_function(rt, made, state, "createSign", "createSign", 2);
    define_unimplemented_function(rt, made, state, "createVerify", "createVerify", 2);
    define_unimplemented_function(rt, made, state, "diffieHellman", "diffieHellman", 2);
    _ = define_module_function(rt, made, state, "generatePrime", crypto_prime.generate_prime_body, "generatePrime", 3);
    _ = define_module_function(rt, made, state, "generatePrimeSync", crypto_prime.generate_prime_sync_body, "generatePrimeSync", 1);
    _ = define_module_function(rt, made, state, "getCiphers", get_ciphers_body, "", 0);
    _ = define_module_function(
        rt,
        made,
        state,
        "getCipherInfo",
        get_cipher_info_body,
        "getCipherInfo",
        1,
    );
    _ = define_module_function(rt, made, state, "getCurves", get_curves_body, "", 0);
    // node's crypto.js exports createDiffieHellmanGroup as getDiffieHellman too.
    node_shared.define_data(rt, made, runtime_state.label("getDiffieHellman"), create_group, attribute.default_data);
    _ = define_module_function(rt, made, state, "getHashes", get_hashes_body, "", 0);
    _ = define_module_function(rt, made, state, "getMacs", get_macs_body, "", 0);
    _ = define_module_function(rt, made, state, "hkdf", hkdf_body, "hkdf", 6);
    _ = define_module_function(rt, made, state, "hkdfSync", hkdf_sync_body, "hkdfSync", 5);
    define_unimplemented_function(rt, made, state, "parsePKCS12", "parsePKCS12", 1);
    _ = define_module_function(rt, made, state, "pbkdf2", pbkdf2_body, "pbkdf2", 6);
    _ = define_module_function(rt, made, state, "pbkdf2Sync", pbkdf2_sync_body, "pbkdf2Sync", 5);
    define_unimplemented_function(rt, made, state, "generateKeyPair", "generateKeyPair", 3);
    define_unimplemented_function(rt, made, state, "generateKeyPairSync", "generateKeyPairSync", 2);
    _ = define_module_function(rt, made, state, "generateKey", generate_key_body, "generateKey", 3);
    _ = define_module_function(
        rt,
        made,
        state,
        "generateKeySync",
        generate_key_sync_body,
        "generateKeySync",
        2,
    );
    define_unimplemented_function(rt, made, state, "privateDecrypt", "", 2);
    define_unimplemented_function(rt, made, state, "privateEncrypt", "", 2);
    define_unimplemented_function(rt, made, state, "publicDecrypt", "", 2);
    define_unimplemented_function(rt, made, state, "publicEncrypt", "", 2);
    _ = define_module_function(rt, made, state, "randomBytes", random_bytes_body, "randomBytes", 2);
    _ = define_module_function(rt, made, state, "randomFill", random_fill_body, "randomFill", 4);
    _ = define_module_function(
        rt,
        made,
        state,
        "randomFillSync",
        random_fill_sync_body,
        "randomFillSync",
        1,
    );
    _ = define_module_function(rt, made, state, "randomInt", random_int_body, "randomInt", 3);
    _ = define_module_function(rt, made, state, "randomUUID", random_uuid_body, "randomUUID", 1);
    _ = define_module_function(
        rt,
        made,
        state,
        "randomUUIDv7",
        random_uuid_v7_body,
        "randomUUIDv7",
        1,
    );
    _ = define_module_function(rt, made, state, "scrypt", scrypt_body, "scrypt", 4);
    _ = define_module_function(rt, made, state, "scryptSync", scrypt_sync_body, "scryptSync", 3);
    define_unimplemented_function(rt, made, state, "sign", "signOneShot", 4);
    _ = define_module_function(rt, made, state, "setEngine", set_engine_body, "setEngine", 2);
    _ = define_module_function(rt, made, state, "timingSafeEqual", timing_safe_equal_body, "", 0);
    _ = define_module_function(rt, made, state, "getFips", get_fips_body, "getFips", 0);
    _ = define_module_function(rt, made, state, "setFips", set_fips_body, "setFips", 1);
    define_unimplemented_function(rt, made, state, "verify", "verifyOneShot", 5);
    _ = define_module_function(rt, made, state, "hash", hash_once_body, "hash", 3);
    define_unimplemented_function(rt, made, state, "encapsulate", "encapsulate", 2);
    define_unimplemented_function(rt, made, state, "decapsulate", "decapsulate", 3);
    for ([_][]const u8{
        "Certificate", "Cipheriv", "Decipheriv", "DiffieHellman",
        "DiffieHellmanGroup", "ECDH", "Hash", "Hmac", "KeyObject", "Sign",
        "Verify", "X509Certificate",
    }) |name| {
        const class = try node_shared.state_get(rt, state, name);
        node_shared.define_data(rt, made, name, class, attribute.default_data);
    }
    _ = define_module_function(
        rt,
        made,
        state,
        "secureHeapUsed",
        secure_heap_used_body,
        "secureHeapUsed",
        0,
    );
    const constants = make_constants(rt, state);
    node_shared.define_data(
        rt,
        made,
        "constants",
        constants,
        attribute.enumerable,
    );
    define_module_getter(rt, made, state, "webcrypto", webcrypto_getter_body);
    define_module_getter(rt, made, state, "subtle", subtle_getter_body);
    define_module_getter(rt, made, state, "getRandomValues", get_random_values_getter_body);
    try node_modules.set_export(rt, index, "default", made);
    for (export_names) |name| {
        const value = try node_shared.property(rt, made, name);
        assert(value != value_module.empty_value);
        try node_modules.set_export(rt, index, name, value);
    }
    assert(value_module.is_object(made));
}

//
// Defines a getter on the crypto module object, enumerable and not
// configurable, as node's webcrypto, subtle and getRandomValues are.
//
pub fn define_module_getter(
    rt: *Runtime,
    target: Value,
    state: Value,
    name: []const u8,
    comptime body: define.NativeBody,
) void {
    assert(name.len > 0);
    assert(value_module.is_object(target));
    const getter = make_closure(rt, body, "get", 0, state);
    object.define_accessor_with_attributes(
        rt,
        target,
        define.key_of(rt, name),
        getter,
        undefined_value,
        attribute.enumerable,
    );
}

//
// The webcrypto getter: the global crypto object.
//
pub fn webcrypto_getter_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = held_of(call);
    const made = try node_shared.state_get(rt, state, "crypto");
    assert(value_module.is_object(made));
    return made;
}

//
// The subtle getter: the SubtleCrypto instance.
//
pub fn subtle_getter_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = held_of(call);
    const made = try node_shared.state_get(rt, state, "subtle");
    assert(value_module.is_object(made));
    return made;
}

//
// The getRandomValues getter: the module's own function, separate from the
// Crypto method as node's is, made once and held in the state.
//
pub fn get_random_values_getter_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = held_of(call);
    const held = try node_shared.state_get(rt, state, "moduleGetRandomValues");
    if (value_module.is_object(held)) {
        return held;
    }
    const made = node_shared.make_plain_function(
        rt,
        module_get_random_values_body,
        "getRandomValues",
        1,
        state,
    );
    node_shared.state_set(rt, state, "moduleGetRandomValues", made);
    assert(value_module.is_object(made));
    return made;
}

test {
    _ = @import("node-crypto.test.zig");
}
