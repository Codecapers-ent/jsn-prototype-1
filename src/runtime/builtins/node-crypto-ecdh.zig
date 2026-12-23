//
// node:crypto's ECDH class, createECDH and ECDH.convertKey: a translation of node v26.15.0's
// lib/internal/crypto/diffiehellman.js (ECDH, its prototype methods, getFormat and convertKey) and
// lib/crypto.js (createECDH), with what their internalBinding('crypto') handles do written
// natively: node's src/crypto/crypto_ec.cc (ECDH::New, GenerateKeys, ComputeSecret, GetPublicKey,
// GetPrivateKey, SetPrivateKey, IsKeyValidForCurve, IsKeyPairValid and ConvertKey), the
// ECKeyPointer and ECPointPointer code it reaches in deps/ncrypto, and OpenSSL 3.5's elliptic
// curve code, which node-crypto-ec.zig does.
//
// Left out: ECDH.prototype.setPublicKey and the handle's setPublicKey, which node deprecates
// (DEP0031), as CLAUDE.md's rule on deprecations has it; docs/scope.md lists it.
//

const std = @import("std");
const crypto = @import("node-crypto.zig");
const crypto_dh = @import("node-crypto-dh.zig");
const crypto_prime = @import("node-crypto-prime.zig");
const curves = @import("node-crypto-ec-curves.zig");
const define = @import("define.zig");
const ec = @import("node-crypto-ec.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const node_shared = @import("node-shared.zig");
const node_util = @import("node-util.zig");
const object = @import("../object.zig");
const operators = @import("../operators.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const attribute = property_table.attribute;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const undefined_value = value_module.undefined_value;

//
// The string the binding's computeSecret returns, in place of a Buffer, for a public key that is
// no point of the curve, which the JavaScript turns into ERR_CRYPTO_ECDH_INVALID_PUBLIC_KEY.
//
pub const invalid_public_key = "ERR_CRYPTO_ECDH_INVALID_PUBLIC_KEY";

//
// What OBJ_sn2nid and EC_GROUP_new_by_curve_name make of a curve name.
//
pub const Lookup = union(enum) {
    //
    // The name names no OpenSSL object.
    //
    not_an_object,

    //
    // The name names an OpenSSL object that is no curve, such as SHA256.
    //
    not_a_curve,

    //
    // The curve the name names.
    //
    curve: *const curves.Curve,
};

//
// Looks a curve name up as node does: its UTF-8, up to any NUL, as the C string OBJ_sn2nid reads.
//
pub fn lookup_curve(name: []const u8) Lookup {
    const end = std.mem.indexOfScalar(u8, name, 0) orelse name.len;
    const short = name[0..end];
    if (!ec.is_object_name(short)) {
        return .not_an_object;
    }
    if (ec.find_curve(short)) |curve| {
        return .{ .curve = curve };
    }
    return .not_a_curve;
}

//
// Looks up the curve the string `name` names.
//
pub fn lookup_curve_value(rt: *Runtime, name: Value) Lookup {
    var bytes = crypto.text_bytes(rt, name);
    defer bytes.deinit(runtime_state.system_allocator(rt));
    return lookup_curve(bytes.items);
}

//
// node's ERR_CRYPTO_INVALID_CURVE, which node_errors.h throws for a name OBJ_sn2nid does not find.
//
pub fn throw_invalid_curve(rt: *Runtime) Thrown {
    return crypto.throw_coded_error(rt, "TypeError", "ERR_CRYPTO_INVALID_CURVE", "Invalid EC curve name");
}

//
// node's ERR_CRYPTO_OPERATION_FAILED with `message`.
//
pub fn throw_operation_failed(rt: *Runtime, message: []const u8) Thrown {
    return crypto.throw_coded_error(rt, "Error", "ERR_CRYPTO_OPERATION_FAILED", message);
}

// THE BINDING'S ECDH HANDLE

//
// The state of one handle, read from its record: the curve, the private key and the public
// point, and whether the pair is known to be valid, has_valid_key_pair_.
//
pub const Key = struct {
    //
    // The curve the handle was made for.
    //
    curve: *const curves.Curve,

    //
    // The private key, or null before one is generated or set.
    //
    private_key: ?ec.Limbs = null,

    //
    // The public point, or null before a key is generated or set.
    //
    public_key: ?ec.Point = null,

    //
    // Whether the pair is known to be valid, which generateKeys sets and setPrivateKey clears.
    //
    valid_pair: bool = false,
};

//
// Reads the key the handle's record holds.
//
pub fn key_of_record(rt: *Runtime, record: Value) Key {
    const index: usize = @intFromFloat(crypto.field_number(rt, record, "curve"));
    var key: Key = .{
        .curve = &curves.curves[index],
        .valid_pair = crypto.field_bool(rt, record, "validPair"),
    };
    const group = ec.init(key.curve);
    if (crypto_dh.record_bytes(rt, record, "privateKey")) |bytes| {
        defer runtime_state.system_allocator(rt).free(bytes);
        key.private_key = ec.from_bytes(bytes);
        std.crypto.secureZero(u8, bytes);
    }
    if (crypto_dh.record_bytes(rt, record, "publicKey")) |bytes| {
        defer runtime_state.system_allocator(rt).free(bytes);
        key.public_key = ec.decode(&group, bytes) catch unreachable;
    }
    return key;
}

//
// Writes `key` back into the handle's record: the private key as its minimal bytes, the public
// point uncompressed.
//
pub fn store_key(rt: *Runtime, state: Value, record: Value, key: *const Key) Thrown!void {
    const group = ec.init(key.curve);
    if (key.private_key) |private_key| {
        var bytes: [ec.max_limbs * 8]u8 = undefined;
        const length = (ec.bit_length(private_key) + 7) / 8;
        ec.to_bytes(private_key, bytes[0..length]);
        crypto.set_field(rt, record, "privateKey", try crypto.buffer_from_bytes(rt, state, bytes[0..length]));
        std.crypto.secureZero(u8, &bytes);
    } else {
        crypto.set_field(rt, record, "privateKey", undefined_value);
    }
    if (key.public_key) |point| {
        var bytes: [1 + 2 * ec.max_limbs * 8]u8 = undefined;
        const length = ec.encoded_length(&group, point, .uncompressed);
        ec.encode(&group, point, .uncompressed, bytes[0..length]);
        crypto.set_field(rt, record, "publicKey", try crypto.buffer_from_bytes(rt, state, bytes[0..length]));
    } else {
        crypto.set_field(rt, record, "publicKey", undefined_value);
    }
    crypto.set_field_bool(rt, record, "validPair", key.valid_pair);
}

//
// Returns the record of the handle `this` is, or throws V8's TypeError "Illegal invocation" for a
// method of the binding's template called on another object.
//
pub fn handle_record_of(rt: *Runtime, state: Value, this: Value) Thrown!Value {
    if (value_module.is_object(this)) {
        const handles = try node_shared.state_get(rt, state, "ecdhHandles");
        const record = try node_shared.call_weak_map(rt, handles, "get", &.{this});
        if (record != undefined_value) {
            return record;
        }
    }
    var message: errors.MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    errors.append_text(rt, &message, "Illegal invocation");
    return errors.throw_built(rt, .type_error, &message);
}

//
// The binding's ECDH constructor, ECDH::New: the curve OBJ_sn2nid finds for the name, or
// ERR_CRYPTO_INVALID_CURVE, and a key on it, or ERR_CRYPTO_OPERATION_FAILED for an object that is
// no curve. The JavaScript passes only strings.
//
pub fn binding_ecdh_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = crypto.state_of(call);
    try node_shared.require_new(rt, call, "ECDH");
    const name = argument(call, 0);
    assert(value_module.is_string(name));
    const curve = switch (lookup_curve_value(rt, name)) {
        .not_an_object => return throw_invalid_curve(rt),
        .not_a_curve => return throw_operation_failed(rt, "Failed to create key using named curve"),
        .curve => |found| found,
    };
    const fallback = runtime_state.intrinsic(rt, .object_prototype);
    const prototype = try node_shared.prototype_from_new_target(rt, call, fallback);
    const target = object.create_object(rt, prototype);
    const record = crypto.make_record(rt);
    const index = (@intFromPtr(curve) - @intFromPtr(&curves.curves[0])) / @sizeOf(curves.Curve);
    crypto.set_field_number(rt, record, "curve", @floatFromInt(index));
    try store_key(rt, state, record, &.{ .curve = curve });
    const handles = try node_shared.state_get(rt, state, "ecdhHandles");
    _ = try node_shared.call_weak_map(rt, handles, "set", &.{ target, record });
    return target;
}

//
// The handle's generateKeys, ECDH::GenerateKeys: a new random key pair, which is known to be
// valid.
//
pub fn handle_generate_keys_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = crypto.state_of(call);
    const record = try handle_record_of(rt, state, call.this);
    var key = key_of_record(rt, record);
    const group = ec.init(key.curve);
    crypto.random_source_runtime = rt;
    defer crypto.random_source_runtime = null;
    const private_key = ec.random_private_key(&group, crypto_prime.fill_from_runtime);
    key.private_key = private_key;
    key.public_key = ec.multiply_secret(&group, private_key, ec.generator(&group));
    key.valid_pair = true;
    try store_key(rt, state, record, &key);
    return undefined_value;
}

//
// ncrypto's ECKeyPointer::checkKey, which IsKeyPairValid calls: the private key in [1, n - 1],
// the public point on the curve, the one the private key gives, and through EVP_PKEY_public_check
// and EVP_PKEY_private_check. OpenSSL takes no SM2 key into an EC EVP_PKEY, so an SM2 key never
// passes.
//
pub fn check_key(key: *const Key) bool {
    if (std.mem.eql(u8, key.curve.name, "SM2")) {
        return false;
    }
    const group = ec.init(key.curve);
    if (key.private_key) |private_key| {
        if (!ec.is_private_key(&group, private_key)) return false;
    }
    if (key.public_key) |point| {
        if (!ec.is_on_curve(&group, point)) return false;
    }
    if (key.private_key) |private_key| {
        if (key.public_key) |point| {
            const expected = ec.multiply_secret(&group, private_key, ec.generator(&group));
            if (expected.infinity != point.infinity or !ec.equal(expected.x, point.x) or !ec.equal(expected.y, point.y)) {
                return false;
            }
        }
    }
    if (key.public_key) |point| {
        if (!ec.check_public(&group, point)) return false;
    }
    return true;
}

//
// ncrypto's ECKeyPointer::computeSecret: the x coordinate of the private key times the peer's
// point, as many bytes as the field's degree takes, or null when there is no private key, the
// curve is SM2, the peer's point fails EVP_PKEY_public_check, or the product is the point at
// infinity. `out` must hold field_len bytes.
//
pub fn compute_secret(key: *const Key, peer: ec.Point, out: []u8) bool {
    const group = ec.init(key.curve);
    assert(out.len == group.field_len);
    const private_key = key.private_key orelse return false;
    if (std.mem.eql(u8, key.curve.name, "SM2")) {
        return false;
    }
    if (!ec.check_public(&group, peer)) {
        return false;
    }
    const shared = ec.multiply_secret(&group, private_key, peer);
    if (shared.infinity) {
        return false;
    }
    var x = shared.x;
    if (key.curve.field == .prime) {
        x = ec.fp_from(&group, x);
    }
    ec.to_bytes(x, out);
    return true;
}

//
// The handle's computeSecret, ECDH::ComputeSecret: ERR_CRYPTO_INVALID_KEYPAIR for a key pair that
// is not valid, the string ERR_CRYPTO_ECDH_INVALID_PUBLIC_KEY for a buffer that is no point, else
// the secret, or ERR_CRYPTO_OPERATION_FAILED.
//
pub fn handle_compute_secret_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = crypto.state_of(call);
    const record = try handle_record_of(rt, state, call.this);
    var key = key_of_record(rt, record);
    if (!key.valid_pair) {
        if (!check_key(&key)) {
            return crypto.throw_coded_error(rt, "RangeError", "ERR_CRYPTO_INVALID_KEYPAIR", "Invalid key pair");
        }
        key.valid_pair = true;
        crypto.set_field_bool(rt, record, "validPair", true);
    }
    const gpa = runtime_state.system_allocator(rt);
    const bytes = try crypto_dh.contents_of(rt, argument(call, 0), "buffer");
    defer gpa.free(bytes);
    const group = ec.init(key.curve);
    const peer = ec.decode(&group, bytes) catch return crypto.text(rt, invalid_public_key);
    var secret: [ec.max_limbs * 8]u8 = undefined;
    defer std.crypto.secureZero(u8, &secret);
    if (!compute_secret(&key, peer, secret[0..group.field_len])) {
        return throw_operation_failed(rt, "Failed to compute ECDH key");
    }
    return crypto.buffer_from_bytes(rt, state, secret[0..group.field_len]);
}

//
// The form the number node's getFormat passes names.
//
pub fn form_of(value: Value) ec.Form {
    const number = value_module.to_number_unchecked(value);
    if (number == 2) return .compressed;
    if (number == 6) return .hybrid;
    return .uncompressed;
}

//
// Returns `point` encoded in `form` as a Buffer, ECPointToBuffer.
//
pub fn point_buffer(rt: *Runtime, state: Value, group: *const ec.Group, point: ec.Point, form: ec.Form) Thrown!Value {
    var bytes: [1 + 2 * ec.max_limbs * 8]u8 = undefined;
    const length = ec.encoded_length(group, point, form);
    ec.encode(group, point, form, bytes[0..length]);
    return crypto.buffer_from_bytes(rt, state, bytes[0..length]);
}

//
// The handle's getPublicKey(form), ECDH::GetPublicKey: the public point in the form, or
// ERR_CRYPTO_OPERATION_FAILED before there is one.
//
pub fn handle_get_public_key_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = crypto.state_of(call);
    const record = try handle_record_of(rt, state, call.this);
    const key = key_of_record(rt, record);
    const point = key.public_key orelse return throw_operation_failed(rt, "Failed to get ECDH public key");
    const group = ec.init(key.curve);
    return point_buffer(rt, state, &group, point, form_of(argument(call, 0)));
}

//
// The handle's getPrivateKey, ECDH::GetPrivateKey: the private key in as few bytes as it takes,
// or ERR_CRYPTO_OPERATION_FAILED before there is one.
//
pub fn handle_get_private_key_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = crypto.state_of(call);
    const record = try handle_record_of(rt, state, call.this);
    const held = crypto.field(rt, record, "privateKey");
    if (held == undefined_value) {
        return throw_operation_failed(rt, "Failed to get ECDH private key");
    }
    const bytes = crypto_dh.record_bytes(rt, record, "privateKey").?;
    defer runtime_state.system_allocator(rt).free(bytes);
    defer std.crypto.secureZero(u8, bytes);
    return crypto.buffer_from_bytes(rt, state, bytes);
}

//
// The handle's setPrivateKey(buffer), ECDH::SetPrivateKey: ERR_OUT_OF_RANGE for a buffer over
// 2^31 - 1 bytes, ERR_CRYPTO_INVALID_KEYTYPE for a key outside [1, n - 1], else the key and the
// public point it gives, a pair no longer known to be valid.
//
pub fn handle_set_private_key_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = crypto.state_of(call);
    const record = try handle_record_of(rt, state, call.this);
    const gpa = runtime_state.system_allocator(rt);
    const bytes = try crypto_dh.contents_of(rt, argument(call, 0), "key");
    defer gpa.free(bytes);
    defer std.crypto.secureZero(u8, bytes);
    var key = key_of_record(rt, record);
    const group = ec.init(key.curve);
    const significant = crypto_dh.minimal(bytes);
    const fits = significant.len <= ec.max_limbs * 8;
    const private_key = if (fits) ec.from_bytes(significant) else ec.zero;
    if (!fits or !ec.is_private_key(&group, private_key)) {
        return crypto.throw_coded_error(rt, "RangeError", "ERR_CRYPTO_INVALID_KEYTYPE", "Private key is not valid for specified curve.");
    }
    key.private_key = private_key;
    key.public_key = ec.multiply_secret(&group, private_key, ec.generator(&group));
    key.valid_pair = false;
    try store_key(rt, state, record, &key);
    return undefined_value;
}

//
// The binding's ECDHConvertKey(key, curve, form), ECDH::ConvertKey: an empty string for an empty
// key, ERR_CRYPTO_INVALID_CURVE for a name OBJ_sn2nid does not find, ERR_CRYPTO_OPERATION_FAILED
// for an object that is no curve or a key that is no point, else the point in the form.
//
pub fn binding_convert_key(rt: *Runtime, state: Value, key: Value, curve_name: Value, form: Value) Thrown!Value {
    const gpa = runtime_state.system_allocator(rt);
    const bytes = try crypto_dh.contents_of(rt, key, "key");
    defer gpa.free(bytes);
    if (bytes.len == 0) {
        return crypto.text(rt, "");
    }
    const curve = switch (lookup_curve_value(rt, curve_name)) {
        .not_an_object => return throw_invalid_curve(rt),
        .not_a_curve => return throw_operation_failed(rt, "Failed to get EC_GROUP"),
        .curve => |found| found,
    };
    const group = ec.init(curve);
    const point = ec.decode(&group, bytes) catch return throw_operation_failed(rt, "Failed to convert Buffer to EC_POINT");
    return point_buffer(rt, state, &group, point, form_of(form));
}

// THE JAVASCRIPT

//
// node's getFormat(format): POINT_CONVERSION_COMPRESSED, _HYBRID or _UNCOMPRESSED, or
// ERR_CRYPTO_ECDH_INVALID_FORMAT for any other truthy format.
//
pub fn get_format(rt: *Runtime, format: Value) Thrown!Value {
    const conversions = @import("../conversions.zig");
    if (conversions.to_boolean(format)) {
        if (value_module.is_string(format) and string.equals_latin1(rt, format, "compressed")) {
            return value_module.from_number(@intFromEnum(ec.Form.compressed));
        }
        if (value_module.is_string(format) and string.equals_latin1(rt, format, "hybrid")) {
            return value_module.from_number(@intFromEnum(ec.Form.hybrid));
        }
        if (!value_module.is_string(format) or !string.equals_latin1(rt, format, "uncompressed")) {
            const message = try node_util.format_arguments_value(rt, &.{ crypto.text(rt, "Invalid ECDH format: %s"), format });
            const made = try crypto.make_coded_error(rt, "TypeError", "ERR_CRYPTO_ECDH_INVALID_FORMAT", "Invalid ECDH format");
            try crypto.set_property(rt, made, "message", message);
            return runtime_state.throw_value(rt, made);
        }
    }
    return value_module.from_number(@intFromEnum(ec.Form.uncompressed));
}

//
// node's validateString(value, name): ERR_INVALID_ARG_TYPE for anything but a string.
//
pub fn validate_string(rt: *Runtime, state: Value, value: Value, name: []const u8) Thrown!void {
    if (!value_module.is_string(value)) {
        return crypto.throw_invalid_arg_type(rt, state, name, crypto.text(rt, "string"), value);
    }
}

//
// node's ECDH(curve), which makes a new object when `this` is not an ECDH, as its
// `if (!(this instanceof ECDH)) return new ECDH(curve)` does.
//
pub fn ecdh_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = crypto.state_of(call);
    const constructor = try node_shared.state_get(rt, state, "ECDH");
    const made = try node_shared.begin_construct(rt, call);
    const this = if (made != undefined_value) made else call.this;
    if (!try operators.instance_of(rt, this, constructor)) {
        return function.construct(rt, constructor, &.{argument(call, 0)}, constructor);
    }
    const curve = argument(call, 0);
    try validate_string(rt, state, curve, "curve");
    const binding = try node_shared.state_get(rt, state, "bindingECDH");
    const handle = try function.construct(rt, binding, &.{curve}, binding);
    const key = try node_shared.state_get(rt, state, "kHandle");
    try object.set_property(rt, this, key, handle);
    return node_shared.finish_construct(made, undefined_value);
}

//
// node's ECDH.prototype.generateKeys(encoding, format): new keys, then this.getPublicKey(encoding,
// format).
//
pub fn ecdh_generate_keys_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = crypto.state_of(call);
    _ = try crypto_dh.call_handle(rt, state, call.this, "generateKeys", &.{});
    return crypto_dh.call_on(rt, call.this, "getPublicKey", &.{ argument(call, 0), argument(call, 1) });
}

//
// node's ECDH.prototype.getPublicKey(encoding, format).
//
pub fn ecdh_get_public_key_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = crypto.state_of(call);
    const form = try get_format(rt, argument(call, 1));
    const key = try crypto_dh.call_handle(rt, state, call.this, "getPublicKey", &.{form});
    return crypto_dh.encode(rt, key, argument(call, 0));
}

//
// node's ECDH.convertKey(key, curve, inEnc, outEnc, format).
//
pub fn convert_key_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = crypto.state_of(call);
    const curve = argument(call, 1);
    try validate_string(rt, state, curve, "curve");
    const key = try crypto_dh.array_buffer_or_view(rt, state, argument(call, 0), "key", argument(call, 2));
    const form = try get_format(rt, argument(call, 4));
    const converted = try binding_convert_key(rt, state, key, curve, form);
    return crypto_dh.encode(rt, converted, argument(call, 3));
}

//
// node's createECDH(curve) in crypto.js.
//
pub fn create_ecdh_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = crypto.state_of(call);
    const constructor = try node_shared.state_get(rt, state, "ECDH");
    return function.construct(rt, constructor, &.{argument(call, 0)}, constructor);
}

//
// Makes the binding's ECDH handle class and the JavaScript ECDH function, its prototype methods
// (computeSecret, setPrivateKey and getPrivateKey are DiffieHellman.prototype's own functions, as
// node assigns them) and ECDH.convertKey, keeping them in `state`. crypto_dh.install runs first.
//
pub fn install(rt: *Runtime, state: Value) Thrown!void {
    node_shared.state_set(rt, state, "ecdhHandles", try node_shared.make_weak_map(rt));
    const object_prototype = runtime_state.intrinsic(rt, .object_prototype);
    const handle_prototype = object.create_object(rt, object_prototype);
    const binding = node_shared.create_class(rt, binding_ecdh_body, "ECDH", 0, handle_prototype, 0, state);
    inline for (.{
        .{ "generateKeys", handle_generate_keys_body },
        .{ "computeSecret", handle_compute_secret_body },
        .{ "getPublicKey", handle_get_public_key_body },
        .{ "getPrivateKey", handle_get_private_key_body },
        .{ "setPrivateKey", handle_set_private_key_body },
    }) |method| {
        _ = node_shared.define_method_on(rt, handle_prototype, method[0], method[1], 0, state, true);
    }
    node_shared.state_set(rt, state, "bindingECDH", binding);
    const ecdh = node_shared.make_plain_function(rt, ecdh_body, "ECDH", 1, state);
    node_shared.state_set(rt, state, "ECDH", ecdh);
    const prototype = try crypto.property(rt, ecdh, "prototype");
    const diffie_hellman = try node_shared.state_get(rt, state, "DiffieHellman");
    const dh_prototype = try crypto.property(rt, diffie_hellman, "prototype");
    // DEP0031: ECDH.prototype.setPublicKey is left out.
    for ([_][]const u8{ "computeSecret", "setPrivateKey", "getPrivateKey" }) |name| {
        const shared = try crypto.property(rt, dh_prototype, name);
        object.define_property_with_attributes(rt, prototype, define.key_of(rt, name), shared, attribute.default_data);
    }
    _ = crypto_dh.assign_method(rt, prototype, "generateKeys", "generateKeys", ecdh_generate_keys_body, 2, state);
    _ = crypto_dh.assign_method(rt, prototype, "getPublicKey", "getPublicKey", ecdh_get_public_key_body, 2, state);
    _ = crypto_dh.assign_method(rt, ecdh, "convertKey", "convertKey", convert_key_body, 5, state);
}

test {
    _ = @import("node-crypto-ecdh.test.zig");
}
