//
// Makes Bun.CSRF, whose tokens are a time, random bytes and an HMAC over them: a port of
// src/csrf/lib.rs and src/runtime/api/csrf_jsc.rs of Bun 1.4.5 over the standard library's HMAC.
// bun-global.zig calls define_csrf.
//

const std = @import("std");
const bun_program = @import("bun-program.zig");
const define = @import("define.zig");
const node_modules = @import("node-modules.zig");
const node_shared = @import("node-shared.zig");
const node_url = @import("node-url.zig");
const object = @import("../object.zig");
const platform_module = @import("../platform.zig");
const runtime_state = @import("../runtime-state.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const sha2 = std.crypto.hash.sha2;
const undefined_value = value_module.undefined_value;

//
// The bytes before a token's signature: 8 of time, 16 random and 8 of how long it lasts.
//
pub const payload_length: usize = 32;

//
// The longest signature, SHA-512's.
//
pub const signature_limit: usize = 64;

//
// How long a token lasts unless a time is given: a day, in milliseconds.
//
pub const default_duration: u64 = 24 * 60 * 60 * 1000;

//
// The hash algorithms a token is signed with.
//
pub const Algorithm = enum { blake2b256, blake2b512, sha256, sha384, sha512, sha512_256 };

//
// The names of each algorithm, in any case, as src/runtime/crypto/EVP.rs lists them.
//
pub const algorithm_names = [_]struct { []const u8, Algorithm }{
    .{ "blake2b256", .blake2b256 },
    .{ "blake2b512", .blake2b512 },
    .{ "sha256", .sha256 },
    .{ "sha-256", .sha256 },
    .{ "sha384", .sha384 },
    .{ "sha-384", .sha384 },
    .{ "sha512", .sha512 },
    .{ "sha-512", .sha512 },
    .{ "sha512-256", .sha512_256 },
    .{ "sha-512/256", .sha512_256 },
    .{ "sha-512256", .sha512_256 },
    .{ "sha-512_256", .sha512_256 },
};

//
// The ways a token is written as text.
//
pub const Format = enum { base64, base64url, hex };

//
// The options both functions share, read from their object. The caller frees them with
// free_options.
//
pub const Options = struct {
    //
    // The session the token is for, or null. Owned.
    //
    session: ?[]u8,

    //
    // The milliseconds a token lasts, 0 for ever.
    //
    duration: u64,

    //
    // How the token is written.
    //
    format: Format,

    //
    // The hash the token is signed with.
    //
    algorithm: Algorithm,
};

//
// Defines Bun.CSRF with generate and verify, and makes the secret used when none is given,
// 16 random bytes for the whole run.
//
pub fn define_csrf(rt: *Runtime, bun: Value, state: Value) Thrown!void {
    const csrf = object.create_plain_object(rt);
    _ = node_shared.define_method_on(rt, csrf, "generate", generate_body, 1, state, true);
    _ = node_shared.define_method_on(rt, csrf, "verify", verify_body, 1, state, true);
    var random: [8]u8 = undefined;
    platform_module.fill_random(&rt.platform, &random);
    const secret = std.fmt.bytesToHex(random, .lower);
    node_shared.state_set(rt, state, "csrfSecret", node_shared.text_value(rt, &secret));
    bun_program.define_open(rt, bun, "CSRF", csrf);
    assert(value_module.is_object(csrf));
}

//
// Throws Bun's ERR_INVALID_ARG_TYPE with a message of its own.
//
pub fn refuse(rt: *Runtime, message: []const u8) Thrown {
    return bun_program.throw_with_code(rt, .type_error, "ERR_INVALID_ARG_TYPE", message);
}

//
// Reads a text that may be left out, refusing another type and empty text. Owned by the caller.
//
pub fn optional_text(rt: *Runtime, value: Value, kind: []const u8, empty: []const u8) Thrown!?[]u8 {
    if (value_module.is_nullish(value)) {
        return null;
    }
    if (!value_module.is_string(value)) {
        return refuse(rt, kind);
    }
    const text = node_url.utf8_of_string(rt, value);
    if (text.len == 0) {
        node_url.allocator_of(rt).free(text);
        return refuse(rt, empty);
    }
    return text;
}

//
// Reads the options both functions share; `dictionary` and `duration_name` are the names Bun's
// errors give the object and the time.
//
pub fn read_options(
    rt: *Runtime,
    options: Value,
    comptime dictionary: []const u8,
    comptime duration_name: []const u8,
) Thrown!Options {
    var read: Options = .{
        .session = null,
        .duration = default_duration,
        .format = .base64url,
        .algorithm = .sha256,
    };
    if (!node_shared.has_object_type(options)) {
        return read;
    }
    read.duration = try read_duration(
        rt,
        try node_shared.property(rt, options, duration_name),
        dictionary ++ "." ++ duration_name,
    );
    read.format = try read_format(rt, try node_shared.property(rt, options, "encoding"));
    const algorithm = try node_shared.property(rt, options, "algorithm");
    if (algorithm != undefined_value) {
        read.algorithm = try read_algorithm(rt, algorithm, dictionary ++ ".algorithm must be a string");
    }
    read.session = try optional_text(
        rt,
        try node_shared.property(rt, options, "sessionId"),
        dictionary ++ ".sessionId must be a string",
        "sessionId must be a non-empty string",
    );
    return read;
}

//
// Frees what read_options gives.
//
pub fn free_options(rt: *Runtime, options: *const Options) void {
    if (options.session) |session| {
        node_url.allocator_of(rt).free(session);
    }
}

//
// Reads a whole number of milliseconds, a day when it is left out.
//
pub fn read_duration(rt: *Runtime, value: Value, name: []const u8) Thrown!u64 {
    if (value == undefined_value) {
        return default_duration;
    }
    const allocator = node_url.allocator_of(rt);
    const received = try bun_program.described_value(rt, value);
    defer allocator.free(received);
    if (!value_module.is_number(value)) {
        const format = "The \"{s}\" property must be of type number. Received {s}";
        return bun_program.throw_formatted(rt, .type_error, "ERR_INVALID_ARG_TYPE", format, .{ name, received });
    }
    const number = value_module.to_number_unchecked(value);
    const text = try bun_program.number_text(rt, value);
    defer allocator.free(text);
    if (number != @trunc(number) or std.math.isNan(number)) {
        const format = "The value of \"{s}\" is out of range. It must be an integer. Received {s}";
        return bun_program.throw_formatted(rt, .range_error, "ERR_OUT_OF_RANGE", format, .{ name, text });
    }
    if (number < 0 or number > 9007199254740991) {
        const format = "The value of \"{s}\" is out of range. " ++
            "It must be >= 0 && <= 9007199254740991. Received {s}";
        return bun_program.throw_formatted(rt, .range_error, "ERR_OUT_OF_RANGE", format, .{ name, text });
    }
    return @intFromFloat(number);
}

//
// Reads how a token is written, base64url when it is left out.
//
pub fn read_format(rt: *Runtime, value: Value) Thrown!Format {
    if (value == undefined_value) {
        return .base64url;
    }
    const text = try node_url.text_argument(rt, value);
    defer node_url.allocator_of(rt).free(text);
    if (text.len == 0) {
        return .base64url;
    }
    inline for (@typeInfo(Format).@"enum".fields) |field| {
        if (std.ascii.eqlIgnoreCase(text, field.name)) {
            return @field(Format, field.name);
        }
    }
    return refuse(rt, "Invalid format: must be 'base64', 'base64url', or 'hex'");
}

//
// Reads the name of a hash algorithm.
//
pub fn read_algorithm(rt: *Runtime, value: Value, kind: []const u8) Thrown!Algorithm {
    if (!value_module.is_string(value)) {
        return refuse(rt, kind);
    }
    const text = node_url.utf8_of_string(rt, value);
    defer node_url.allocator_of(rt).free(text);
    for (algorithm_names) |entry| {
        if (std.ascii.eqlIgnoreCase(text, entry[0])) {
            return entry[1];
        }
    }
    return refuse(rt, "Algorithm not supported");
}

//
// Signs a token's payload and its session with the secret and returns the signature, a part of
// `buffer`.
//
pub fn sign(
    algorithm: Algorithm,
    secret: []const u8,
    payload: []const u8,
    session: []const u8,
    buffer: *[signature_limit]u8,
) []const u8 {
    return switch (algorithm) {
        .blake2b256 => sign_with(std.crypto.hash.blake2.Blake2b256, secret, payload, session, buffer),
        .blake2b512 => sign_with(std.crypto.hash.blake2.Blake2b512, secret, payload, session, buffer),
        .sha256 => sign_with(sha2.Sha256, secret, payload, session, buffer),
        .sha384 => sign_with(sha2.Sha384, secret, payload, session, buffer),
        .sha512 => sign_with(sha2.Sha512, secret, payload, session, buffer),
        .sha512_256 => sign_with(sha2.Sha512_256, secret, payload, session, buffer),
    };
}

//
// Signs with one hash, as sign does.
//
pub fn sign_with(
    comptime Hash: type,
    secret: []const u8,
    payload: []const u8,
    session: []const u8,
    buffer: *[signature_limit]u8,
) []const u8 {
    const Hmac = std.crypto.auth.hmac.Hmac(Hash);
    var hmac = Hmac.init(secret);
    hmac.update(payload);
    hmac.update(session);
    hmac.final(buffer[0..Hmac.mac_length]);
    return buffer[0..Hmac.mac_length];
}

//
// Bun.CSRF.generate(secret, options): a new token as text.
//
pub fn generate_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const allocator = node_url.allocator_of(rt);
    const options = try read_options(rt, argument(call, 1), "CSRFGenerateOptions", "expiresIn");
    defer free_options(rt, &options);
    const secret = try secret_text(rt, call, argument(call, 0), "secret must be a string");
    defer allocator.free(secret);
    var token: [payload_length + signature_limit]u8 = undefined;
    const now: u64 = @intFromFloat(@max(@floor(bun_program.wall_clock(rt)), 0));
    std.mem.writeInt(u64, token[0..8], now, .big);
    platform_module.fill_random(&rt.platform, token[8..24]);
    std.mem.writeInt(u64, token[24..32], options.duration, .big);
    const payload = token[0..payload_length];
    const signature = sign(options.algorithm, secret, payload, options.session orelse "", token[payload_length..]);
    const bytes = token[0 .. payload_length + signature.len];
    var text: [token.len * 2]u8 = undefined;
    switch (options.format) {
        .base64 => return node_shared.text_value(rt, std.base64.standard.Encoder.encode(&text, bytes)),
        .base64url => return node_shared.text_value(rt, std.base64.url_safe_no_pad.Encoder.encode(&text, bytes)),
        .hex => {
            var writer = std.Io.Writer.fixed(&text);
            writer.print("{x}", .{bytes}) catch unreachable;
            return node_shared.text_value(rt, writer.buffered());
        },
    }
}

//
// Returns the secret given, or the run's own. Owned by the caller.
//
pub fn secret_text(rt: *Runtime, call: *const NativeCall, value: Value, kind: []const u8) Thrown![]u8 {
    if (try optional_text(rt, value, kind, "Secret must be a non-empty string")) |given| {
        return given;
    }
    const own = try node_shared.state_get(rt, node_shared.state_of(call), "csrfSecret");
    return node_url.utf8_of_string(rt, own);
}

//
// Bun.CSRF.verify(token, options): whether the token is signed with the secret and has not run
// out.
//
pub fn verify_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const allocator = node_url.allocator_of(rt);
    const token_value = argument(call, 0);
    if (!value_module.is_string(token_value)) {
        return refuse(rt, "token must be a string");
    }
    const token = node_url.utf8_of_string(rt, token_value);
    defer allocator.free(token);
    if (token.len == 0) {
        return refuse(rt, "Token must be a non-empty string");
    }
    const given = argument(call, 1);
    var secret_value = undefined_value;
    if (node_shared.has_object_type(given)) {
        secret_value = try node_shared.property(rt, given, "secret");
    }
    const options = try read_options(rt, given, "CSRFVerifyOptions", "maxAge");
    defer free_options(rt, &options);
    const secret = try secret_text(rt, call, secret_value, "CSRFVerifyOptions.secret must be a string");
    defer allocator.free(secret);
    const now: u64 = @intFromFloat(@max(@floor(bun_program.wall_clock(rt)), 0));
    return value_module.from_boolean(is_valid_token(token, secret, now, &options));
}

//
// Checks a token's text against the secret at the time `now`.
//
pub fn is_valid_token(token: []const u8, secret: []const u8, now: u64, options: *const Options) bool {
    var buffer: [payload_length + signature_limit]u8 = undefined;
    const bytes = decode_token(token, options.format, &buffer) orelse {
        return false;
    };
    if (bytes.len < 64) {
        return false;
    }
    const timestamp = std.mem.readInt(u64, bytes[0..8], .big);
    const expires_in = std.mem.readInt(u64, bytes[24..32], .big);
    for ([_]u64{ expires_in, options.duration }) |duration| {
        if (duration > 0) {
            const end = std.math.add(u64, timestamp, duration) catch {
                return false;
            };
            if (now > end) {
                return false;
            }
        }
    }
    var expected: [signature_limit]u8 = undefined;
    const signature = sign(options.algorithm, secret, bytes[0..payload_length], options.session orelse "", &expected);
    const received = bytes[payload_length..];
    if (received.len != signature.len) {
        return false;
    }
    var difference: u8 = 0;
    for (received, signature) |left, right| {
        difference |= left ^ right;
    }
    return difference == 0;
}

//
// Reads a token's text into `buffer` and returns its bytes, or null when it is not in the
// format. Either base64 alphabet is read, with or without padding.
//
pub fn decode_token(token: []const u8, format: Format, buffer: *[payload_length + signature_limit]u8) ?[]const u8 {
    if (format == .hex) {
        return std.fmt.hexToBytes(buffer, token) catch {
            return null;
        };
    }
    const trimmed = std.mem.trimEnd(u8, std.mem.trim(u8, token, "\r\n\t \x0b"), "=");
    var text: [buffer.len * 2]u8 = undefined;
    if (trimmed.len == 0 or trimmed.len > text.len) {
        return null;
    }
    for (trimmed, 0..) |byte, index| {
        text[index] = switch (byte) {
            '+' => '-',
            '/' => '_',
            else => byte,
        };
    }
    const decoder = std.base64.url_safe_no_pad.Decoder;
    const length = decoder.calcSizeForSlice(text[0..trimmed.len]) catch {
        return null;
    };
    if (length > buffer.len) {
        return null;
    }
    decoder.decode(buffer[0..length], text[0..trimmed.len]) catch {
        return null;
    };
    return buffer[0..length];
}

test {
    _ = @import("bun-csrf.test.zig");
}
