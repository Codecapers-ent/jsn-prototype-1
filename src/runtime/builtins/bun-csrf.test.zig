//
// Tests bun-csrf.zig's check of a token's text, which needs no runtime, with a token that Bun
// made. compat/bun checks the functions against Bun itself.
//

const std = @import("std");
const bun_csrf = @import("bun-csrf.zig");

const expect = std.testing.expect;

//
// A token of Bun.CSRF.generate("a"), for ever short of the time it holds running out.
//
const token = "AAABotaeZr_Y3UEsri1ikkvYJXkH4_USAAAAAAUmXAC3x1yucWohfx-zUwyyVcAC07TnvUtNiOn4SeZS";

test "a token is good for its secret until it runs out" {
    const options: bun_csrf.Options = .{
        .session = null,
        .duration = 0,
        .format = .base64url,
        .algorithm = .sha256,
    };
    var buffer: [bun_csrf.payload_length + bun_csrf.signature_limit]u8 = undefined;
    const bytes = bun_csrf.decode_token(token, .base64url, &buffer).?;
    const made = std.mem.readInt(u64, bytes[0..8], .big);
    try expect(!bun_csrf.is_valid_token(token, "b", made, &options));
    try expect(!bun_csrf.is_valid_token(token, "a", made + bun_csrf.default_duration + 1, &options));
    try expect(!bun_csrf.is_valid_token("zz", "a", made, &options));
    try expect(!bun_csrf.is_valid_token("", "a", made, &options));
}
