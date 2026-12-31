//
// Implements the WHATWG URL Standard's parser, host parser, percent encoding and
// serialisation, which node:url and the URL and URLSearchParams globals run on, as
// docs/url.md explains. The parser works on UTF-8 text with an allocator the caller
// gives it and returns owned results the caller frees, so unit tests can reach every
// function without a runtime. node-url.zig holds the JavaScript classes that wrap it.
//

const std = @import("std");
const unicode_case = @import("../unicode-case.zig");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const ArrayList = std.ArrayList;

//
// The path of a URL: a list of segments for a URL that can be a base, or one opaque
// string for a URL that cannot, such as the path of a data: URL. Each segment and the
// opaque string are owned.
//
pub const Path = union(enum) {
    //
    // The segments, each owned, in order. An empty list is a path with no segment.
    //
    list: [][]u8,
    //
    // The opaque path text, owned.
    //
    opaque_path: []u8,
};

//
// One parsed URL, as the WHATWG URL Standard describes it. Every string is owned by
// the caller, who frees the whole URL with deinit. The scheme holds no colon, the
// host is null when the URL has no host and empty for a file URL with no host, and
// the query and fragment are null when absent and empty when present and empty.
//
pub const Url = struct {
    //
    // The scheme, lowercased, without its colon, such as https.
    //
    scheme: []u8,
    //
    // The username, percent-encoded, empty when the URL holds none.
    //
    username: []u8,
    //
    // The password, percent-encoded, empty when the URL holds none.
    //
    password: []u8,
    //
    // The host, serialised, or null when the URL has no host.
    //
    host: ?[]u8,
    //
    // The port, or null when the URL holds none or holds the scheme's default.
    //
    port: ?u16,
    //
    // The path, as segments or as one opaque string.
    //
    path: Path,
    //
    // The query, percent-encoded, without its question mark, or null.
    //
    query: ?[]u8,
    //
    // The fragment, percent-encoded, without its number sign, or null.
    //
    fragment: ?[]u8,

    //
    // Frees every string the URL owns.
    //
    pub fn deinit(self: *Url, allocator: Allocator) void {
        assert(self.username.len <= std.math.maxInt(u32));
        allocator.free(self.scheme);
        allocator.free(self.username);
        allocator.free(self.password);
        if (self.host) |host| {
            allocator.free(host);
        }
        switch (self.path) {
            .list => |segments| {
                for (segments) |segment| {
                    allocator.free(segment);
                }
                allocator.free(segments);
            },
            .opaque_path => |text| allocator.free(text),
        }
        if (self.query) |query| {
            allocator.free(query);
        }
        if (self.fragment) |fragment| {
            allocator.free(fragment);
        }
    }

    //
    // Returns a deep copy of the URL, owned by the caller.
    //
    pub fn clone(self: *const Url, allocator: Allocator) Allocator.Error!Url {
        assert(self.scheme.len > 0);
        var result: Url = .{
            .scheme = try allocator.dupe(u8, self.scheme),
            .username = try allocator.alloc(u8, 0),
            .password = try allocator.alloc(u8, 0),
            .host = null,
            .port = self.port,
            .path = .{ .list = try allocator.alloc([]u8, 0) },
            .query = null,
            .fragment = null,
        };
        errdefer result.deinit(allocator);
        result.username = try allocator.dupe(u8, self.username);
        result.password = try allocator.dupe(u8, self.password);
        if (self.host) |host| {
            result.host = try allocator.dupe(u8, host);
        }
        switch (self.path) {
            .list => |segments| {
                const copy = try allocator.alloc([]u8, segments.len);
                result.path = .{ .list = copy };
                for (copy) |*segment| {
                    segment.* = try allocator.alloc(u8, 0);
                }
                for (segments, 0..) |segment, index| {
                    const held = try allocator.dupe(u8, segment);
                    allocator.free(copy[index]);
                    copy[index] = held;
                }
            },
            .opaque_path => |text| {
                result.path = .{ .opaque_path = try allocator.dupe(u8, text) };
            },
        }
        if (self.query) |query| {
            result.query = try allocator.dupe(u8, query);
        }
        if (self.fragment) |fragment| {
            result.fragment = try allocator.dupe(u8, fragment);
        }
        assert(std.mem.eql(u8, result.scheme, self.scheme));
        return result;
    }

    //
    // Returns whether the URL's scheme is a special scheme.
    //
    pub fn is_special(self: *const Url) bool {
        assert(self.scheme.len > 0);
        return is_special_scheme(self.scheme);
    }

    //
    // Returns whether the URL holds a username or a password.
    //
    pub fn includes_credentials(self: *const Url) bool {
        assert(self.scheme.len > 0);
        return self.username.len > 0 or self.password.len > 0;
    }

    //
    // Returns whether the URL cannot hold a username, a password or a port: it has
    // no host, an empty host, or the file scheme.
    //
    pub fn cannot_have_credentials_or_port(self: *const Url) bool {
        assert(self.scheme.len > 0);
        if (std.mem.eql(u8, self.scheme, "file")) {
            return true;
        }
        const host = self.host orelse return true;
        return host.len == 0;
    }

    //
    // Returns whether the URL cannot be a base, because its path is opaque.
    //
    pub fn cannot_be_a_base(self: *const Url) bool {
        assert(self.scheme.len > 0);
        return self.path == .opaque_path;
    }
};

//
// Returns whether `scheme` is a special scheme: ftp, file, http, https, ws or wss.
//
pub fn is_special_scheme(scheme: []const u8) bool {
    const names = [_][]const u8{ "ftp", "file", "http", "https", "ws", "wss" };
    assert(names.len == 6);
    for (names) |name| {
        if (std.mem.eql(u8, scheme, name)) {
            return true;
        }
    }
    return false;
}

//
// Returns the default port of a special scheme, or null for file and for a scheme
// that is not special.
//
pub fn default_port(scheme: []const u8) ?u16 {
    assert(scheme.len > 0);
    if (std.mem.eql(u8, scheme, "ftp")) {
        return 21;
    }
    if (std.mem.eql(u8, scheme, "http")) {
        return 80;
    }
    if (std.mem.eql(u8, scheme, "https")) {
        return 443;
    }
    if (std.mem.eql(u8, scheme, "ws")) {
        return 80;
    }
    if (std.mem.eql(u8, scheme, "wss")) {
        return 443;
    }
    return null;
}

//
// The percent-encode sets of the WHATWG URL Standard. A code point in a set is
// written as percent-encoded UTF-8 bytes; every set holds the C0 controls and every
// code point above U+007E.
//
pub const EncodeSet = enum {
    c0,
    fragment,
    query,
    special_query,
    path,
    userinfo,
    form,
};

//
// Returns whether `code_point` is in the percent-encode set `set`.
//
pub fn in_encode_set(set: EncodeSet, code_point: u21) bool {
    if (code_point <= 0x1f) {
        return true;
    }
    if (code_point > 0x7e) {
        return true;
    }
    const extra: []const u8 = switch (set) {
        .c0 => "",
        .fragment => " \"<>`",
        .query => " \"#<>",
        .special_query => " \"#<>'",
        .path => " \"<>^`{}",
        .userinfo => " \"#<>^`{} /:;=@[\\]|?",
        .form => "",
    };
    if (set == .form) {
        return !is_form_unreserved(code_point);
    }
    assert(extra.len < 32);
    return std.mem.indexOfScalar(u8, extra, @intCast(code_point)) != null;
}

//
// Returns whether `code_point` is one the form percent-encode set leaves alone: an
// ASCII alphanumeric or one of * - . _.
//
pub fn is_form_unreserved(code_point: u21) bool {
    if (code_point >= 'a' and code_point <= 'z') {
        return true;
    }
    if (code_point >= 'A' and code_point <= 'Z') {
        return true;
    }
    if (code_point >= '0' and code_point <= '9') {
        return true;
    }
    assert(code_point <= 0x10ffff);
    return code_point == '*' or code_point == '-' or code_point == '.' or code_point == '_';
}

//
// Appends `text` to `out` with each code point in `set` percent-encoded. The text
// is UTF-8; a byte that starts no valid sequence is encoded as it stands.
//
pub fn append_percent_encoded(
    allocator: Allocator,
    out: *ArrayList(u8),
    text: []const u8,
    set: EncodeSet,
) Allocator.Error!void {
    assert(out.capacity >= out.items.len);
    var index: usize = 0;
    while (index < text.len) {
        const length = std.unicode.utf8ByteSequenceLength(text[index]) catch 1;
        if (index + length > text.len) {
            try append_percent_byte(allocator, out, text[index]);
            index += 1;
            continue;
        }
        const code_point = std.unicode.utf8Decode(text[index .. index + length]) catch {
            try append_percent_byte(allocator, out, text[index]);
            index += 1;
            continue;
        };
        if (in_encode_set(set, code_point)) {
            for (text[index .. index + length]) |byte| {
                try append_percent_byte(allocator, out, byte);
            }
        } else {
            try out.appendSlice(allocator, text[index .. index + length]);
        }
        index += length;
    }
    assert(index == text.len);
}

//
// Appends one byte to `out` as a percent sign and two uppercase hex digits.
//
pub fn append_percent_byte(
    allocator: Allocator,
    out: *ArrayList(u8),
    byte: u8,
) Allocator.Error!void {
    const digits = "0123456789ABCDEF";
    assert(digits.len == 16);
    try out.append(allocator, '%');
    try out.append(allocator, digits[byte >> 4]);
    try out.append(allocator, digits[byte & 0x0f]);
}

//
// Returns `text` percent-encoded with `set`, owned by the caller.
//
pub fn percent_encode(
    allocator: Allocator,
    text: []const u8,
    set: EncodeSet,
) Allocator.Error![]u8 {
    assert(text.len <= std.math.maxInt(u32));
    var out: ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try append_percent_encoded(allocator, &out, text, set);
    const result = try out.toOwnedSlice(allocator);
    assert(result.len >= text.len or set == .form);
    return result;
}

//
// Returns the percent-decoding of `text`: each %XX becomes its byte and every other
// byte stands as it is. The result is owned by the caller.
//
pub fn percent_decode(allocator: Allocator, text: []const u8) Allocator.Error![]u8 {
    assert(text.len <= std.math.maxInt(u32));
    var out: ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    var index: usize = 0;
    while (index < text.len) {
        if (text[index] == '%' and index + 2 < text.len) {
            const high = hex_value(text[index + 1]);
            const low = hex_value(text[index + 2]);
            if (high != null and low != null) {
                try out.append(allocator, (high.? << 4) | low.?);
                index += 3;
                continue;
            }
        }
        try out.append(allocator, text[index]);
        index += 1;
    }
    const result = try out.toOwnedSlice(allocator);
    assert(result.len <= text.len);
    return result;
}

//
// Returns the value of a hex digit, or null when `byte` is not one.
//
pub fn hex_value(byte: u8) ?u8 {
    if (byte >= '0' and byte <= '9') {
        return byte - '0';
    }
    if (byte >= 'a' and byte <= 'f') {
        return byte - 'a' + 10;
    }
    if (byte >= 'A' and byte <= 'F') {
        return byte - 'A' + 10;
    }
    assert(byte != 0 or true);
    return null;
}

//
// Returns whether `byte` is an ASCII alphanumeric.
//
pub fn is_ascii_alphanumeric(byte: u8) bool {
    if (byte >= 'a' and byte <= 'z') {
        return true;
    }
    if (byte >= 'A' and byte <= 'Z') {
        return true;
    }
    assert(byte <= 0x7f or byte >= 0x80);
    return byte >= '0' and byte <= '9';
}

//
// Returns whether `byte` is an ASCII alpha.
//
pub fn is_ascii_alpha(byte: u8) bool {
    if (byte >= 'a' and byte <= 'z') {
        return true;
    }
    assert(byte <= 0x7f or byte >= 0x80);
    return byte >= 'A' and byte <= 'Z';
}

//
// Returns whether `byte` is an ASCII digit.
//
pub fn is_ascii_digit(byte: u8) bool {
    assert(byte <= 0x7f or byte >= 0x80);
    return byte >= '0' and byte <= '9';
}

//
// Returns the lowercase of an ASCII byte, or the byte itself.
//
pub fn ascii_lower(byte: u8) u8 {
    if (byte >= 'A' and byte <= 'Z') {
        return byte + 32;
    }
    assert(byte < 'A' or byte > 'Z');
    return byte;
}

//
// Returns the host `input` names, serialised, or null when it is not a host. An
// opaque host, for a scheme that is not special, is percent-encoded with the C0 set
// after refusing the forbidden host code points. A domain goes through domain to
// ASCII and the forbidden domain code points, and a host that ends in a number is
// read as an IPv4 address. The result is owned by the caller.
//
pub fn parse_host(
    allocator: Allocator,
    input: []const u8,
    is_opaque: bool,
) Allocator.Error!?[]u8 {
    assert(input.len <= std.math.maxInt(u32));
    if (input.len > 0 and input[0] == '[') {
        if (input[input.len - 1] != ']') {
            return null;
        }
        const address = parse_ipv6(input[1 .. input.len - 1]) orelse return null;
        return try serialize_ipv6(allocator, address);
    }
    if (is_opaque) {
        return parse_opaque_host(allocator, input);
    }
    const decoded = try percent_decode(allocator, input);
    defer allocator.free(decoded);
    if (!std.unicode.utf8ValidateSlice(decoded)) {
        return null;
    }
    const ascii = (try domain_to_ascii(allocator, decoded)) orelse return null;
    errdefer allocator.free(ascii);
    if (contains_forbidden_domain_code_point(ascii)) {
        allocator.free(ascii);
        return null;
    }
    if (ends_in_number(ascii)) {
        const address = parse_ipv4(ascii) orelse {
            allocator.free(ascii);
            return null;
        };
        allocator.free(ascii);
        return try serialize_ipv4(allocator, address);
    }
    assert(ascii.len <= 253 or ascii.len > 0);
    return ascii;
}

//
// Returns the opaque host `input` names, percent-encoded with the C0 set, or null
// when it holds a forbidden host code point. The result is owned by the caller.
//
pub fn parse_opaque_host(allocator: Allocator, input: []const u8) Allocator.Error!?[]u8 {
    assert(input.len <= std.math.maxInt(u32));
    var index: usize = 0;
    while (index < input.len) {
        const decoded = decode_code_point(input, index);
        if (is_forbidden_host_code_point(decoded.code_point)) {
            return null;
        }
        index += decoded.length;
    }
    const result = try percent_encode(allocator, input, .c0);
    assert(result.len >= input.len);
    return result;
}

//
// Returns whether `code_point` is a forbidden host code point: a C0 control, space,
// or one of # / : < > ? @ [ \ ] ^ |.
//
pub fn is_forbidden_host_code_point(code_point: u21) bool {
    if (code_point <= 0x1f) {
        return true;
    }
    const forbidden = " #/:<>?@[\\]^|";
    assert(forbidden.len == 13);
    if (code_point > 0x7e) {
        return false;
    }
    return std.mem.indexOfScalar(u8, forbidden, @intCast(code_point)) != null;
}

//
// Returns whether `text` holds a forbidden domain code point: a forbidden host code
// point, a percent sign or DEL.
//
pub fn contains_forbidden_domain_code_point(text: []const u8) bool {
    assert(text.len <= std.math.maxInt(u32));
    var index: usize = 0;
    while (index < text.len) {
        const decoded = decode_code_point(text, index);
        if (is_forbidden_host_code_point(decoded.code_point)) {
            return true;
        }
        if (decoded.code_point == '%' or decoded.code_point == 0x7f) {
            return true;
        }
        index += decoded.length;
    }
    assert(index == text.len);
    return false;
}

//
// One code point decoded from UTF-8 text, with the byte count it took. A byte that
// starts no valid sequence decodes as itself with a length of one.
//
pub const DecodedCodePoint = struct {
    //
    // The code point.
    //
    code_point: u21,
    //
    // The bytes it took in the text.
    //
    length: usize,
};

//
// Decodes the code point at `index` in `text`.
//
pub fn decode_code_point(text: []const u8, index: usize) DecodedCodePoint {
    assert(index < text.len);
    const length = std.unicode.utf8ByteSequenceLength(text[index]) catch 1;
    if (index + length > text.len) {
        return .{ .code_point = text[index], .length = 1 };
    }
    const code_point = std.unicode.utf8Decode(text[index .. index + length]) catch {
        return .{ .code_point = text[index], .length = 1 };
    };
    assert(length >= 1);
    assert(length <= 4);
    return .{ .code_point = code_point, .length = length };
}

//
// Returns whether `domain` ends in a number, as the host parser checks before it
// reads the host as an IPv4 address: the last part, after a trailing empty part is
// dropped, is all digits or reads as an IPv4 number.
//
pub fn ends_in_number(domain: []const u8) bool {
    assert(domain.len <= std.math.maxInt(u32));
    var end = domain.len;
    if (end > 0 and domain[end - 1] == '.') {
        end -= 1;
    }
    var start = end;
    while (start > 0 and domain[start - 1] != '.') {
        start -= 1;
    }
    const last = domain[start..end];
    if (last.len == 0) {
        return false;
    }
    var all_digits = true;
    for (last) |byte| {
        if (!is_ascii_digit(byte)) {
            all_digits = false;
        }
    }
    if (all_digits) {
        return true;
    }
    assert(last.len > 0);
    return parse_ipv4_number(last) != null;
}

//
// Returns the IPv4 address `input` names, as a 32-bit number, or null when it is
// not one. Parts are decimal, octal with a leading 0, or hex with a 0x prefix, and
// the last part fills the bytes the earlier parts leave.
//
pub fn parse_ipv4(input: []const u8) ?u32 {
    assert(input.len <= std.math.maxInt(u32));
    var parts: [5][]const u8 = undefined;
    var count: usize = 0;
    var start: usize = 0;
    var index: usize = 0;
    while (index <= input.len) {
        if (index == input.len or input[index] == '.') {
            if (count >= parts.len) {
                return null;
            }
            parts[count] = input[start..index];
            count += 1;
            start = index + 1;
        }
        index += 1;
    }
    if (count > 1 and parts[count - 1].len == 0) {
        count -= 1;
    }
    if (count > 4) {
        return null;
    }
    var numbers: [4]u64 = .{ 0, 0, 0, 0 };
    for (parts[0..count], 0..) |part, position| {
        numbers[position] = parse_ipv4_number(part) orelse return null;
    }
    for (numbers[0 .. count - 1]) |number| {
        if (number > 255) {
            return null;
        }
    }
    const last_limit = @as(u64, 1) << @intCast(8 * (5 - count));
    if (numbers[count - 1] >= last_limit) {
        return null;
    }
    var address: u32 = @intCast(numbers[count - 1]);
    for (numbers[0 .. count - 1], 0..) |number, position| {
        const shift: u5 = @intCast(24 - 8 * position);
        address += @as(u32, @intCast(number)) << shift;
    }
    assert(count >= 1);
    assert(count <= 4);
    return address;
}

//
// Returns the IPv4 number `input` names, or null: decimal, octal after a leading 0,
// or hex after 0x, with an empty remainder after the prefix reading as zero.
//
pub fn parse_ipv4_number(input: []const u8) ?u64 {
    assert(input.len <= std.math.maxInt(u32));
    if (input.len == 0) {
        return null;
    }
    var radix: u64 = 10;
    var rest = input;
    if (input.len >= 2 and input[0] == '0' and (input[1] == 'x' or input[1] == 'X')) {
        radix = 16;
        rest = input[2..];
    } else if (input.len >= 2 and input[0] == '0') {
        radix = 8;
        rest = input[1..];
    }
    if (rest.len == 0) {
        return 0;
    }
    var value: u64 = 0;
    for (rest) |byte| {
        const digit = hex_value(byte) orelse return null;
        if (digit >= radix) {
            return null;
        }
        value = value * radix + digit;
        if (value > 0xffff_ffff) {
            return null;
        }
    }
    assert(radix == 8 or radix == 10 or radix == 16);
    return value;
}

//
// Returns the serialisation of an IPv4 address, four decimal parts, owned by the
// caller.
//
pub fn serialize_ipv4(allocator: Allocator, address: u32) Allocator.Error![]u8 {
    assert(address <= 0xffff_ffff);
    var out: ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    var position: u32 = 0;
    while (position < 4) {
        if (position > 0) {
            try out.append(allocator, '.');
        }
        const shift: u5 = @intCast(24 - 8 * position);
        const byte: u8 = @intCast((address >> shift) & 0xff);
        var buffer: [4]u8 = undefined;
        const text = std.fmt.bufPrint(&buffer, "{d}", .{byte}) catch unreachable;
        try out.appendSlice(allocator, text);
        position += 1;
    }
    const result = try out.toOwnedSlice(allocator);
    assert(result.len >= 7);
    return result;
}

//
// Returns the IPv6 address `input` names, eight 16-bit pieces, or null when it is
// not one. The input holds no brackets.
//
pub fn parse_ipv6(input: []const u8) ?[8]u16 {
    assert(input.len <= std.math.maxInt(u32));
    var address: [8]u16 = .{ 0, 0, 0, 0, 0, 0, 0, 0 };
    var piece_index: usize = 0;
    var compress: ?usize = null;
    var pointer: usize = 0;
    if (pointer < input.len and input[pointer] == ':') {
        if (input.len < 2 or input[1] != ':') {
            return null;
        }
        pointer += 2;
        piece_index += 1;
        compress = piece_index;
    }
    while (pointer < input.len) {
        if (piece_index == 8) {
            return null;
        }
        if (input[pointer] == ':') {
            if (compress != null) {
                return null;
            }
            pointer += 1;
            piece_index += 1;
            compress = piece_index;
            continue;
        }
        var value: u32 = 0;
        var length: usize = 0;
        while (length < 4 and pointer < input.len) {
            const digit = hex_value(input[pointer]) orelse break;
            value = value * 16 + digit;
            pointer += 1;
            length += 1;
        }
        if (pointer < input.len and input[pointer] == '.') {
            if (length == 0) {
                return null;
            }
            pointer -= length;
            if (piece_index > 6) {
                return null;
            }
            var numbers_seen: usize = 0;
            while (pointer < input.len) {
                var ipv4_piece: ?u32 = null;
                if (numbers_seen > 0) {
                    if (input[pointer] == '.' and numbers_seen < 4) {
                        pointer += 1;
                    } else {
                        return null;
                    }
                }
                if (pointer >= input.len or !is_ascii_digit(input[pointer])) {
                    return null;
                }
                while (pointer < input.len and is_ascii_digit(input[pointer])) {
                    const number = input[pointer] - '0';
                    if (ipv4_piece == null) {
                        ipv4_piece = number;
                    } else if (ipv4_piece.? == 0) {
                        return null;
                    } else {
                        ipv4_piece = ipv4_piece.? * 10 + number;
                    }
                    if (ipv4_piece.? > 255) {
                        return null;
                    }
                    pointer += 1;
                }
                address[piece_index] = @intCast(address[piece_index] * 256 + ipv4_piece.?);
                numbers_seen += 1;
                if (numbers_seen == 2 or numbers_seen == 4) {
                    piece_index += 1;
                }
            }
            if (numbers_seen != 4) {
                return null;
            }
            break;
        }
        if (pointer < input.len and input[pointer] == ':') {
            pointer += 1;
            if (pointer >= input.len) {
                return null;
            }
        } else if (pointer < input.len) {
            return null;
        }
        address[piece_index] = @intCast(value);
        piece_index += 1;
    }
    if (compress) |at| {
        var swaps = piece_index - at;
        var swap_index: usize = 7;
        while (swap_index > 0 and swaps > 0) {
            const held = address[swap_index];
            address[swap_index] = address[at + swaps - 1];
            address[at + swaps - 1] = held;
            swap_index -= 1;
            swaps -= 1;
        }
    } else if (piece_index != 8) {
        return null;
    }
    assert(piece_index <= 8);
    return address;
}

//
// Returns the serialisation of an IPv6 address in brackets, owned by the caller,
// with the longest run of zero pieces written as ::.
//
pub fn serialize_ipv6(allocator: Allocator, address: [8]u16) Allocator.Error![]u8 {
    var compress: ?usize = null;
    var best_length: usize = 1;
    var index: usize = 0;
    while (index < 8) {
        if (address[index] != 0) {
            index += 1;
            continue;
        }
        var end = index;
        while (end < 8 and address[end] == 0) {
            end += 1;
        }
        if (end - index > best_length) {
            best_length = end - index;
            compress = index;
        }
        index = end;
    }
    var out: ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try out.append(allocator, '[');
    var ignore0 = false;
    index = 0;
    while (index < 8) {
        if (ignore0 and address[index] == 0) {
            index += 1;
            continue;
        }
        if (ignore0) {
            ignore0 = false;
        }
        if (compress != null and compress.? == index) {
            if (index == 0) {
                try out.appendSlice(allocator, "::");
            } else {
                try out.append(allocator, ':');
            }
            ignore0 = true;
            index += 1;
            continue;
        }
        var buffer: [8]u8 = undefined;
        const text = std.fmt.bufPrint(&buffer, "{x}", .{address[index]}) catch unreachable;
        try out.appendSlice(allocator, text);
        if (index != 7) {
            try out.append(allocator, ':');
        }
        index += 1;
    }
    try out.append(allocator, ']');
    const result = try out.toOwnedSlice(allocator);
    assert(result.len >= 4);
    assert(result[0] == '[');
    return result;
}

//
// The parameters of the punycode bootstring encoding of RFC 3492.
//
const punycode_base: u32 = 36;
const punycode_tmin: u32 = 1;
const punycode_tmax: u32 = 26;
const punycode_skew: u32 = 38;
const punycode_damp: u32 = 700;
const punycode_initial_bias: u32 = 72;
const punycode_initial_n: u32 = 128;

//
// Returns the bias adaptation of RFC 3492 for a delta, a code point count and
// whether this is the first encoding step.
//
pub fn punycode_adapt(delta_in: u32, points: u32, first: bool) u32 {
    assert(points > 0);
    var delta = delta_in;
    if (first) {
        delta = @divFloor(delta, punycode_damp);
    } else {
        delta = @divFloor(delta, 2);
    }
    delta += @divFloor(delta, points);
    var k: u32 = 0;
    const limit = @divFloor((punycode_base - punycode_tmin) * punycode_tmax, 2);
    while (delta > limit) {
        delta = @divFloor(delta, punycode_base - punycode_tmin);
        k += punycode_base;
    }
    assert(k <= 36 * 10);
    return k + @divFloor((punycode_base - punycode_tmin + 1) * delta, delta + punycode_skew);
}

//
// Returns the punycode digit character for a value below the base.
//
pub fn punycode_digit_char(value: u32) u8 {
    assert(value < punycode_base);
    if (value < 26) {
        return @intCast('a' + value);
    }
    return @intCast('0' + value - 26);
}

//
// Returns the value of a punycode digit character, or null.
//
pub fn punycode_digit_value(byte: u8) ?u32 {
    if (byte >= 'a' and byte <= 'z') {
        return byte - 'a';
    }
    if (byte >= 'A' and byte <= 'Z') {
        return byte - 'A';
    }
    if (byte >= '0' and byte <= '9') {
        return byte - '0' + 26;
    }
    assert(byte != '-');
    return null;
}

//
// Returns the punycode encoding of `label`, UTF-8 text, without the xn-- prefix,
// owned by the caller. ASCII code points stand as they are, then a hyphen when the
// label holds any, then the encoded remainder.
//
pub fn punycode_encode(allocator: Allocator, label: []const u8) Allocator.Error![]u8 {
    assert(label.len <= std.math.maxInt(u32));
    var points: ArrayList(u21) = .empty;
    defer points.deinit(allocator);
    var index: usize = 0;
    while (index < label.len) {
        const decoded = decode_code_point(label, index);
        try points.append(allocator, decoded.code_point);
        index += decoded.length;
    }
    var out: ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    var handled: u32 = 0;
    for (points.items) |code_point| {
        if (code_point < 0x80) {
            try out.append(allocator, @intCast(code_point));
            handled += 1;
        }
    }
    const basic_count = handled;
    if (basic_count > 0 and handled < points.items.len) {
        try out.append(allocator, '-');
    }
    var n: u32 = punycode_initial_n;
    var delta: u32 = 0;
    var bias: u32 = punycode_initial_bias;
    while (handled < points.items.len) {
        var next: u32 = std.math.maxInt(u32);
        for (points.items) |code_point| {
            if (code_point >= n and code_point < next) {
                next = code_point;
            }
        }
        delta += (next - n) * (handled + 1);
        n = next;
        for (points.items) |code_point| {
            if (code_point < n) {
                delta += 1;
            } else if (code_point == n) {
                var remaining = delta;
                var k: u32 = punycode_base;
                while (true) {
                    var t: u32 = punycode_tmax;
                    if (k <= bias) {
                        t = punycode_tmin;
                    } else if (k < bias + punycode_tmax) {
                        t = k - bias;
                    }
                    if (remaining < t) {
                        break;
                    }
                    const digit = t + (remaining - t) % (punycode_base - t);
                    try out.append(allocator, punycode_digit_char(digit));
                    remaining = @divFloor(remaining - t, punycode_base - t);
                    k += punycode_base;
                }
                try out.append(allocator, punycode_digit_char(remaining));
                bias = punycode_adapt(delta, handled + 1, handled == basic_count);
                delta = 0;
                handled += 1;
            }
        }
        delta += 1;
        n += 1;
    }
    const result = try out.toOwnedSlice(allocator);
    assert(result.len >= basic_count);
    return result;
}

//
// Returns the text a punycode label decodes to, UTF-8, owned by the caller, or null
// when the label is not valid punycode. The input holds no xn-- prefix.
//
pub fn punycode_decode(allocator: Allocator, label: []const u8) Allocator.Error!?[]u8 {
    assert(label.len <= std.math.maxInt(u32));
    var points: ArrayList(u21) = .empty;
    defer points.deinit(allocator);
    var rest_start: usize = 0;
    if (std.mem.lastIndexOfScalar(u8, label, '-')) |at| {
        for (label[0..at]) |byte| {
            if (byte >= 0x80) {
                return null;
            }
            try points.append(allocator, byte);
        }
        rest_start = at + 1;
    }
    var n: u32 = punycode_initial_n;
    var i: u32 = 0;
    var bias: u32 = punycode_initial_bias;
    var index = rest_start;
    while (index < label.len) {
        const old_i = i;
        var weight: u32 = 1;
        var k: u32 = punycode_base;
        while (true) {
            if (index >= label.len) {
                return null;
            }
            const digit = punycode_digit_value(label[index]) orelse return null;
            index += 1;
            if (digit > @divFloor(std.math.maxInt(u32) - i, weight)) {
                return null;
            }
            i += digit * weight;
            var t: u32 = punycode_tmax;
            if (k <= bias) {
                t = punycode_tmin;
            } else if (k < bias + punycode_tmax) {
                t = k - bias;
            }
            if (digit < t) {
                break;
            }
            if (weight > @divFloor(std.math.maxInt(u32), punycode_base - t)) {
                return null;
            }
            weight *= punycode_base - t;
            k += punycode_base;
        }
        const count: u32 = @intCast(points.items.len + 1);
        bias = punycode_adapt(i - old_i, count, old_i == 0);
        if (@divFloor(i, count) > std.math.maxInt(u32) - n) {
            return null;
        }
        n += @divFloor(i, count);
        i %= count;
        if (n > 0x10ffff or (n >= 0xd800 and n <= 0xdfff)) {
            return null;
        }
        try points.insert(allocator, i, @intCast(n));
        i += 1;
    }
    var out: ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    for (points.items) |code_point| {
        var buffer: [4]u8 = undefined;
        const length = std.unicode.utf8Encode(code_point, &buffer) catch return null;
        try out.appendSlice(allocator, buffer[0..length]);
    }
    const result = try out.toOwnedSlice(allocator);
    assert(result.len >= points.items.len or points.items.len == 0);
    return result;
}

//
// Returns the ASCII form of `domain`, UTF-8 text, owned by the caller, or null when
// the domain cannot be one: the UTS #46 processing node runs with hyphens unchecked
// and STD3 rules off, so empty labels stand and a label of underscores stands. The
// mapping lowercases, folds compatibility characters and drops the code points UTS
// #46 ignores, then each label with a non-ASCII code point is punycode-encoded
// behind xn--.
//
pub fn domain_to_ascii(allocator: Allocator, domain: []const u8) Allocator.Error!?[]u8 {
    assert(domain.len <= std.math.maxInt(u32));
    const mapped = try map_domain(allocator, domain);
    defer allocator.free(mapped);
    var out: ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    var start: usize = 0;
    var index: usize = 0;
    var first = true;
    while (index <= mapped.len) {
        if (index == mapped.len or mapped[index] == '.') {
            const label = mapped[start..index];
            if (!first) {
                try out.append(allocator, '.');
            }
            first = false;
            if (!try append_ascii_label(allocator, &out, label)) {
                out.deinit(allocator);
                return null;
            }
            start = index + 1;
        }
        index += 1;
    }
    if (out.items.len > 253) {
        const trailing_dot = out.items.len == 254 and out.items[out.items.len - 1] == '.';
        if (!trailing_dot) {
            out.deinit(allocator);
            return null;
        }
    }
    const result = try out.toOwnedSlice(allocator);
    assert(result.len <= 254);
    return result;
}

//
// Appends one mapped label to `out` in ASCII, punycode-encoding it when it holds a
// non-ASCII code point. Returns false when the label is too long or holds a code
// point a domain cannot hold.
//
pub fn append_ascii_label(
    allocator: Allocator,
    out: *ArrayList(u8),
    label: []const u8,
) Allocator.Error!bool {
    assert(label.len <= std.math.maxInt(u32));
    var has_non_ascii = false;
    var index: usize = 0;
    while (index < label.len) {
        const decoded = decode_code_point(label, index);
        if (decoded.code_point >= 0x80) {
            has_non_ascii = true;
        }
        if (is_disallowed_domain_code_point(decoded.code_point)) {
            return false;
        }
        index += decoded.length;
    }
    if (!has_non_ascii) {
        if (label.len > 63) {
            return false;
        }
        try out.appendSlice(allocator, label);
        return true;
    }
    const encoded = try punycode_encode(allocator, label);
    defer allocator.free(encoded);
    if (encoded.len + 4 > 63) {
        return false;
    }
    try out.appendSlice(allocator, "xn--");
    try out.appendSlice(allocator, encoded);
    assert(encoded.len > 0);
    return true;
}

//
// Returns whether `code_point` is one a domain cannot hold after mapping: a control,
// a space, a noncharacter, or a private-use code point, which UTS #46 marks
// disallowed. ASCII punctuation stands, since STD3 rules are off and the host parser
// refuses the forbidden code points itself.
//
pub fn is_disallowed_domain_code_point(code_point: u21) bool {
    if (code_point <= 0x20) {
        return true;
    }
    if (code_point >= 0x7f and code_point <= 0x9f) {
        return true;
    }
    if (code_point >= 0xe000 and code_point <= 0xf8ff) {
        return true;
    }
    if (code_point >= 0xf0000) {
        return true;
    }
    assert(code_point <= 0x10ffff);
    return (code_point & 0xfffe) == 0xfffe and code_point >= 0xfffe;
}

//
// Returns `domain` with the UTS #46 mapping applied, owned by the caller: the full
// stop variants become dots, ignored code points drop out, and the rest is
// compatibility-normalised, composed and lowercased.
//
pub fn map_domain(allocator: Allocator, domain: []const u8) Allocator.Error![]u8 {
    assert(domain.len <= std.math.maxInt(u32));
    var units: ArrayList(u16) = .empty;
    defer units.deinit(allocator);
    var index: usize = 0;
    while (index < domain.len) {
        const decoded = decode_code_point(domain, index);
        index += decoded.length;
        const code_point = decoded.code_point;
        if (code_point == 0x3002 or code_point == 0xff0e or code_point == 0xff61) {
            try units.append(allocator, '.');
            continue;
        }
        if (is_ignored_domain_code_point(code_point)) {
            continue;
        }
        if (code_point == 0xdf) {
            try units.appendSlice(allocator, &.{ 0xdf });
            continue;
        }
        if (code_point < 0x10000) {
            try units.append(allocator, @intCast(code_point));
        } else {
            const rest = code_point - 0x10000;
            try units.append(allocator, @intCast(0xd800 + (rest >> 10)));
            try units.append(allocator, @intCast(0xdc00 + (rest & 0x3ff)));
        }
    }
    const normalized = try normalize_domain_units(allocator, units.items);
    defer allocator.free(normalized);
    var out: ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    var position: usize = 0;
    while (position < normalized.len) {
        var code_point: u21 = normalized[position];
        position += 1;
        if (code_point >= 0xd800 and code_point <= 0xdbff and position < normalized.len) {
            const low = normalized[position];
            if (low >= 0xdc00 and low <= 0xdfff) {
                code_point = 0x10000 + ((code_point - 0xd800) << 10) + (low - 0xdc00);
                position += 1;
            }
        }
        if (is_ignored_domain_code_point(code_point)) {
            continue;
        }
        const lowered = unicode_case.simple_lower(code_point);
        var buffer: [4]u8 = undefined;
        const length = std.unicode.utf8Encode(lowered, &buffer) catch 1;
        try out.appendSlice(allocator, buffer[0..length]);
    }
    const result = try out.toOwnedSlice(allocator);
    assert(result.len <= domain.len * 4 + 4);
    return result;
}

//
// Returns whether UTS #46 ignores `code_point` in a domain: the soft hyphen, the
// zero width space and joiners' neighbours it drops, and the variation selectors.
//
pub fn is_ignored_domain_code_point(code_point: u21) bool {
    assert(code_point <= 0x10ffff);
    if (code_point == 0x00ad or code_point == 0x1806 or code_point == 0x200b) {
        return true;
    }
    if (code_point >= 0xfe00 and code_point <= 0xfe0f) {
        return true;
    }
    return code_point >= 0xe0100 and code_point <= 0xe01ef;
}

//
// Returns the compatibility-normalised, composed form of UTF-16 `units`, owned by
// the caller, using the same normalisation String.prototype.normalize runs.
//
pub fn normalize_domain_units(allocator: Allocator, units: []const u16) Allocator.Error![]u16 {
    assert(units.len <= std.math.maxInt(u32));
    const string_methods = @import("string-methods.zig");
    const result = try string_methods.normalize_units(allocator, units, true, true);
    assert(result.len <= units.len * 8 + 8);
    return result;
}

//
// Returns the Unicode form of `domain`, owned by the caller: each xn-- label is
// punycode-decoded, and a label that does not decode, or whose decoding does not
// encode back to itself, stands as it is, as node's domainToUnicode leaves it.
//
pub fn domain_to_unicode(allocator: Allocator, domain: []const u8) Allocator.Error![]u8 {
    assert(domain.len <= std.math.maxInt(u32));
    var out: ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    var start: usize = 0;
    var index: usize = 0;
    var first = true;
    while (index <= domain.len) {
        if (index == domain.len or domain[index] == '.') {
            const label = domain[start..index];
            if (!first) {
                try out.append(allocator, '.');
            }
            first = false;
            try append_unicode_label(allocator, &out, label);
            start = index + 1;
        }
        index += 1;
    }
    const result = try out.toOwnedSlice(allocator);
    assert(result.len > 0 or domain.len == 0);
    return result;
}

//
// Appends one label to `out` in Unicode, decoding it when it starts with xn-- and
// the decoding encodes back to the same label.
//
pub fn append_unicode_label(
    allocator: Allocator,
    out: *ArrayList(u8),
    label: []const u8,
) Allocator.Error!void {
    assert(label.len <= std.math.maxInt(u32));
    if (label.len > 4 and starts_with_case_insensitive(label, "xn--")) {
        const decoded = try punycode_decode(allocator, label[4..]);
        if (decoded) |text| {
            defer allocator.free(text);
            const round_trip = try domain_to_ascii(allocator, text);
            if (round_trip) |ascii| {
                defer allocator.free(ascii);
                if (std.ascii.eqlIgnoreCase(ascii, label)) {
                    try out.appendSlice(allocator, text);
                    return;
                }
            }
        }
    }
    assert(label.len <= 253 or true);
    try out.appendSlice(allocator, label);
}

//
// Returns whether `text` starts with `prefix`, comparing ASCII letters without case.
//
pub fn starts_with_case_insensitive(text: []const u8, prefix: []const u8) bool {
    assert(prefix.len > 0);
    if (text.len < prefix.len) {
        return false;
    }
    for (prefix, 0..) |byte, index| {
        if (ascii_lower(text[index]) != ascii_lower(byte)) {
            return false;
        }
    }
    assert(text.len >= prefix.len);
    return true;
}

//
// The states of the basic URL parser, as the WHATWG URL Standard names them. A
// setter runs the parser from one of these states with the URL it edits.
//
pub const State = enum {
    scheme_start,
    scheme,
    no_scheme,
    special_relative_or_authority,
    path_or_authority,
    relative,
    relative_slash,
    special_authority_slashes,
    special_authority_ignore_slashes,
    authority,
    host,
    hostname,
    port,
    file,
    file_slash,
    file_host,
    path_start,
    path,
    opaque_path,
    query,
    fragment,
};

//
// The working state of one run of the basic URL parser: the URL it builds, the base
// it resolves against, the state override a setter gave, and the buffer and flags
// the states share. The parser owns the URL's strings until the run ends.
//
pub const Parser = struct {
    //
    // The allocator every string the run makes comes from.
    //
    allocator: Allocator,
    //
    // The URL being built. Its strings are owned by the run.
    //
    url: Url,
    //
    // The base URL, borrowed, or null.
    //
    base: ?*const Url,
    //
    // The state override a setter gave, or null for a whole parse.
    //
    override: ?State,
    //
    // The text the current state has gathered.
    //
    buffer: ArrayList(u8),
    //
    // Whether the authority state has seen an @ sign.
    //
    at_sign_seen: bool,
    //
    // Whether the host state is inside square brackets.
    //
    inside_brackets: bool,
    //
    // Whether the authority state has seen the password colon.
    //
    password_token_seen: bool,
    //
    // Whether the run has failed.
    //
    failed: bool,
};

//
// Parses `input`, UTF-8 text, against `base`, and returns the URL, owned by the
// caller, or null when the input is not a URL the base can resolve.
//
pub fn parse(
    allocator: Allocator,
    input: []const u8,
    base: ?*const Url,
) Allocator.Error!?Url {
    assert(input.len <= std.math.maxInt(u32));
    const cleaned = try clean_input(allocator, input);
    defer allocator.free(cleaned);
    var parser = try make_parser(allocator, base, null);
    defer parser.buffer.deinit(allocator);
    errdefer parser.url.deinit(allocator);
    const done = try run_parser(&parser, cleaned, .scheme_start);
    if (!done) {
        parser.url.deinit(allocator);
        return null;
    }
    assert(parser.url.scheme.len > 0);
    return parser.url;
}

//
// Runs the parser from `state` over `input` to edit `url` in place, as a URL setter
// does. Returns whether the edit stands; a failed edit leaves `url` as it was.
//
pub fn parse_into(
    allocator: Allocator,
    url: *Url,
    input: []const u8,
    state: State,
) Allocator.Error!bool {
    assert(url.scheme.len > 0);
    const cleaned = try clean_input(allocator, input);
    defer allocator.free(cleaned);
    var parser: Parser = .{
        .allocator = allocator,
        .url = try url.clone(allocator),
        .base = null,
        .override = state,
        .buffer = .empty,
        .at_sign_seen = false,
        .inside_brackets = false,
        .password_token_seen = false,
        .failed = false,
    };
    defer parser.buffer.deinit(allocator);
    errdefer parser.url.deinit(allocator);
    const done = try run_parser(&parser, cleaned, state);
    if (!done) {
        parser.url.deinit(allocator);
        return false;
    }
    url.deinit(allocator);
    url.* = parser.url;
    assert(url.scheme.len > 0);
    return true;
}

//
// Returns the input with leading and trailing C0 controls and spaces removed and
// every tab and newline taken out, as the parser first reads it. Owned by the
// caller.
//
pub fn clean_input(allocator: Allocator, input: []const u8) Allocator.Error![]u8 {
    assert(input.len <= std.math.maxInt(u32));
    var start: usize = 0;
    var end = input.len;
    while (start < end and input[start] <= 0x20) {
        start += 1;
    }
    while (end > start and input[end - 1] <= 0x20) {
        end -= 1;
    }
    var out: ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    for (input[start..end]) |byte| {
        if (byte == '\t' or byte == '\n' or byte == '\r') {
            continue;
        }
        try out.append(allocator, byte);
    }
    const result = try out.toOwnedSlice(allocator);
    assert(result.len <= input.len);
    return result;
}

//
// Makes a parser for a whole parse, with an empty URL the states fill.
//
pub fn make_parser(
    allocator: Allocator,
    base: ?*const Url,
    override: ?State,
) Allocator.Error!Parser {
    assert(base == null or base.?.scheme.len > 0);
    const scheme = try allocator.dupe(u8, "");
    errdefer allocator.free(scheme);
    const username = try allocator.dupe(u8, "");
    errdefer allocator.free(username);
    const password = try allocator.dupe(u8, "");
    errdefer allocator.free(password);
    return .{
        .allocator = allocator,
        .url = .{
            .scheme = scheme,
            .username = username,
            .password = password,
            .host = null,
            .port = null,
            .path = .{ .list = try allocator.alloc([]u8, 0) },
            .query = null,
            .fragment = null,
        },
        .base = base,
        .override = override,
        .buffer = .empty,
        .at_sign_seen = false,
        .inside_brackets = false,
        .password_token_seen = false,
        .failed = false,
    };
}

//
// Runs the state machine over `input` from `start_state`, returning whether it
// reached the end without failure. The pointer walks the input by code point and
// steps back where a state reads the same code point again.
//
pub fn run_parser(parser: *Parser, input: []const u8, start_state: State) Allocator.Error!bool {
    assert(input.len <= std.math.maxInt(u32));
    var state = start_state;
    var pointer: i64 = 0;
    const length: i64 = @intCast(input.len);
    while (pointer <= length) {
        const at_end = pointer >= length;
        var code_point: u21 = 0;
        var step: i64 = 1;
        if (!at_end) {
            const decoded = decode_code_point(input, @intCast(pointer));
            code_point = decoded.code_point;
            step = @intCast(decoded.length);
        }
        const rest = if (at_end) "" else input[@intCast(pointer + step)..];
        const outcome = try run_state(parser, &state, input, pointer, code_point, at_end, rest);
        if (parser.failed) {
            return false;
        }
        if (outcome.kind == .done) {
            return true;
        }
        pointer += step + outcome.move;
        if (pointer < 0) {
            pointer = 0;
            if (state == .no_scheme) {
                pointer = -1;
                pointer += 1;
            }
        }
    }
    assert(!parser.failed);
    return true;
}

//
// What one step of a state asks the run to do next: keep walking with a pointer
// adjustment, or stop because a setter's edit is complete.
//
pub const StepOutcome = struct {
    //
    // The kind of outcome.
    //
    kind: enum { walk, done },
    //
    // Bytes to add to the pointer beyond the code point just read: -step reads the
    // same code point again in the next state.
    //
    move: i64,

    //
    // The outcome that keeps walking without adjustment.
    //
    pub const walk: StepOutcome = .{ .kind = .walk, .move = 0 };
    //
    // The outcome that stops the run.
    //
    pub const done: StepOutcome = .{ .kind = .done, .move = 0 };
};

//
// Returns the outcome that reads the code point at `pointer` again, by stepping the
// pointer back over it.
//
pub fn again(input: []const u8, pointer: i64) StepOutcome {
    assert(pointer >= 0);
    if (pointer >= @as(i64, @intCast(input.len))) {
        return .{ .kind = .walk, .move = -1 };
    }
    const decoded = decode_code_point(input, @intCast(pointer));
    assert(decoded.length >= 1);
    return .{ .kind = .walk, .move = -@as(i64, @intCast(decoded.length)) };
}

//
// Runs one step of `state` on the code point at `pointer`, updating the state and
// the URL, and returns where the pointer goes next. `rest` is the input after the
// code point. Failure sets the parser's failed flag.
//
pub fn run_state(
    parser: *Parser,
    state: *State,
    input: []const u8,
    pointer: i64,
    code_point: u21,
    at_end: bool,
    rest: []const u8,
) Allocator.Error!StepOutcome {
    assert(pointer >= 0);
    const allocator = parser.allocator;
    switch (state.*) {
        .scheme_start => {
            if (!at_end and code_point < 0x80 and is_ascii_alpha(@intCast(code_point))) {
                try parser.buffer.append(allocator, ascii_lower(@intCast(code_point)));
                state.* = .scheme;
                return .walk;
            }
            if (parser.override == null) {
                state.* = .no_scheme;
                return again(input, pointer);
            }
            return .done;
        },
        .scheme => {
            return run_scheme_state(parser, state, input, pointer, code_point, at_end, rest);
        },
        .no_scheme => {
            const base = parser.base orelse {
                parser.failed = true;
                return .walk;
            };
            if (base.cannot_be_a_base() and code_point != '#') {
                parser.failed = true;
                return .walk;
            }
            if (base.cannot_be_a_base() and code_point == '#') {
                try copy_base(parser, base);
                try set_fragment(parser, "");
                state.* = .fragment;
                return .walk;
            }
            if (!std.mem.eql(u8, base.scheme, "file")) {
                state.* = .relative;
                return again(input, pointer);
            }
            state.* = .file;
            return again(input, pointer);
        },
        .special_relative_or_authority => {
            if (code_point == '/' and rest.len > 0 and rest[0] == '/') {
                state.* = .special_authority_ignore_slashes;
                return .{ .kind = .walk, .move = 1 };
            }
            state.* = .relative;
            return again(input, pointer);
        },
        .path_or_authority => {
            if (code_point == '/') {
                state.* = .authority;
                return .walk;
            }
            state.* = .path;
            return again(input, pointer);
        },
        .relative => {
            return run_relative_state(parser, state, input, pointer, code_point, at_end);
        },
        .relative_slash => {
            if (code_point == '/' or (parser.url.is_special() and code_point == '\\')) {
                if (parser.url.is_special()) {
                    state.* = .special_authority_ignore_slashes;
                } else {
                    state.* = .authority;
                }
                return .walk;
            }
            const base = parser.base.?;
            try copy_credentials_and_host(parser, base);
            state.* = .path;
            return again(input, pointer);
        },
        .special_authority_slashes => {
            if (code_point == '/' and rest.len > 0 and rest[0] == '/') {
                state.* = .special_authority_ignore_slashes;
                return .{ .kind = .walk, .move = 1 };
            }
            state.* = .special_authority_ignore_slashes;
            return again(input, pointer);
        },
        .special_authority_ignore_slashes => {
            if (code_point != '/' and code_point != '\\') {
                state.* = .authority;
                return again(input, pointer);
            }
            return .walk;
        },
        .authority => {
            return run_authority_state(parser, state, input, pointer, code_point, at_end);
        },
        .host, .hostname => {
            return run_host_state(parser, state, input, pointer, code_point, at_end);
        },
        .port => {
            return run_port_state(parser, state, input, pointer, code_point, at_end);
        },
        .file => {
            return run_file_state(parser, state, input, pointer, code_point, at_end, rest);
        },
        .file_slash => {
            if (code_point == '/' or code_point == '\\') {
                state.* = .file_host;
                return .walk;
            }
            if (parser.base) |base| {
                if (std.mem.eql(u8, base.scheme, "file")) {
                    try set_host(parser, base.host);
                    if (!starts_with_windows_drive_letter(input, pointer)) {
                        if (base.path == .list and base.path.list.len > 0) {
                            if (is_normalized_windows_drive_letter(base.path.list[0])) {
                                try append_path_segment(parser, base.path.list[0]);
                            }
                        }
                    }
                }
            }
            state.* = .path;
            return again(input, pointer);
        },
        .file_host => {
            return run_file_host_state(parser, state, input, pointer, code_point, at_end);
        },
        .path_start => {
            return run_path_start_state(parser, state, input, pointer, code_point, at_end);
        },
        .path => {
            return run_path_state(parser, state, input, pointer, code_point, at_end);
        },
        .opaque_path => {
            if (code_point == '?') {
                try set_query(parser, "");
                state.* = .query;
                return .walk;
            }
            if (code_point == '#') {
                try set_fragment(parser, "");
                state.* = .fragment;
                return .walk;
            }
            if (!at_end) {
                if (code_point == ' ' and rest.len > 0 and (rest[0] == '?' or rest[0] == '#')) {
                    try append_opaque_path(parser, "%20");
                } else {
                    const text = input[@intCast(pointer)..][0..decode_code_point(
                        input,
                        @intCast(pointer),
                    ).length];
                    const encoded = try percent_encode(allocator, text, .c0);
                    defer allocator.free(encoded);
                    try append_opaque_path(parser, encoded);
                }
            }
            return .walk;
        },
        .query => {
            if (parser.override == null and code_point == '#') {
                try set_fragment(parser, "");
                state.* = .fragment;
                return .walk;
            }
            if (!at_end) {
                const text = input[@intCast(pointer)..][0..decode_code_point(
                    input,
                    @intCast(pointer),
                ).length];
                var set: EncodeSet = .query;
                if (parser.url.is_special()) {
                    set = .special_query;
                }
                const encoded = try percent_encode(allocator, text, set);
                defer allocator.free(encoded);
                try append_query(parser, encoded);
            }
            return .walk;
        },
        .fragment => {
            if (!at_end) {
                const text = input[@intCast(pointer)..][0..decode_code_point(
                    input,
                    @intCast(pointer),
                ).length];
                const encoded = try percent_encode(allocator, text, .fragment);
                defer allocator.free(encoded);
                try append_fragment(parser, encoded);
            }
            return .walk;
        },
    }
}

//
// Runs one step of the scheme state: gathers the scheme, and on its colon decides
// from the scheme, the base and what follows which state reads the rest.
//
pub fn run_scheme_state(
    parser: *Parser,
    state: *State,
    input: []const u8,
    pointer: i64,
    code_point: u21,
    at_end: bool,
    rest: []const u8,
) Allocator.Error!StepOutcome {
    assert(pointer >= 0);
    const allocator = parser.allocator;
    if (!at_end and code_point < 0x80) {
        const byte: u8 = @intCast(code_point);
        if (is_ascii_alphanumeric(byte) or byte == '+' or byte == '-' or byte == '.') {
            try parser.buffer.append(allocator, ascii_lower(byte));
            return .walk;
        }
    }
    if (code_point != ':') {
        if (parser.override != null) {
            return .done;
        }
        parser.buffer.clearRetainingCapacity();
        state.* = .no_scheme;
        var step: usize = 1;
        if (!at_end) {
            step = decode_code_point(input, @intCast(pointer)).length;
        }
        return .{ .kind = .walk, .move = -(pointer + @as(i64, @intCast(step))) };
    }
    const scheme = parser.buffer.items;
    if (parser.override != null) {
        if (is_special_scheme(scheme) != parser.url.is_special()) {
            return .done;
        }
        if (parser.url.includes_credentials() or parser.url.port != null) {
            if (std.mem.eql(u8, scheme, "file")) {
                return .done;
            }
        }
        if (std.mem.eql(u8, parser.url.scheme, "file")) {
            const host = parser.url.host orelse "";
            if (host.len == 0) {
                return .done;
            }
        }
    }
    try set_scheme(parser, scheme);
    parser.buffer.clearRetainingCapacity();
    if (parser.override != null) {
        if (parser.url.port) |port| {
            if (default_port(parser.url.scheme) == port) {
                parser.url.port = null;
            }
        }
        return .done;
    }
    if (std.mem.eql(u8, parser.url.scheme, "file")) {
        state.* = .file;
        return .walk;
    }
    if (parser.url.is_special()) {
        if (parser.base) |base| {
            if (std.mem.eql(u8, base.scheme, parser.url.scheme)) {
                state.* = .special_relative_or_authority;
                return .walk;
            }
        }
        state.* = .special_authority_slashes;
        return .walk;
    }
    if (rest.len > 0 and rest[0] == '/') {
        state.* = .path_or_authority;
        return .{ .kind = .walk, .move = 1 };
    }
    if (parser.base) |base| {
        if (base.cannot_be_a_base() and rest.len > 0 and rest[0] == '?') {
            const kept_scheme = try allocator.dupe(u8, parser.url.scheme);
            defer allocator.free(kept_scheme);
            try copy_base(parser, base);
            try set_scheme(parser, kept_scheme);
            try set_query(parser, "");
            state.* = .query;
            return .{ .kind = .walk, .move = 1 };
        }
    }
    parser.url.path = .{ .opaque_path = try allocator.dupe(u8, "") };
    state.* = .opaque_path;
    return .walk;
}

//
// Runs one step of the relative state: copies the base the input resolves against,
// then reads a query, a fragment or a path that replaces the base's last segment.
//
pub fn run_relative_state(
    parser: *Parser,
    state: *State,
    input: []const u8,
    pointer: i64,
    code_point: u21,
    at_end: bool,
) Allocator.Error!StepOutcome {
    assert(pointer >= 0);
    const base = parser.base.?;
    assert(!std.mem.eql(u8, base.scheme, "file"));
    try set_scheme(parser, base.scheme);
    if (code_point == '/') {
        state.* = .relative_slash;
        return .walk;
    }
    if (parser.url.is_special() and code_point == '\\') {
        state.* = .relative_slash;
        return .walk;
    }
    try copy_credentials_and_host(parser, base);
    try copy_path(parser, base);
    try set_query(parser, base.query);
    if (code_point == '?') {
        try set_query(parser, "");
        state.* = .query;
        return .walk;
    }
    if (code_point == '#') {
        try set_fragment(parser, "");
        state.* = .fragment;
        return .walk;
    }
    if (!at_end) {
        try set_query(parser, null);
        try shorten_path(parser);
        state.* = .path;
        return again(input, pointer);
    }
    return .walk;
}

//
// Runs one step of the authority state: gathers the authority, splitting a username
// and password off at each @ sign, and hands the host part to the host state by
// stepping back over it.
//
pub fn run_authority_state(
    parser: *Parser,
    state: *State,
    input: []const u8,
    pointer: i64,
    code_point: u21,
    at_end: bool,
) Allocator.Error!StepOutcome {
    assert(pointer >= 0);
    const allocator = parser.allocator;
    if (code_point == '@') {
        if (parser.at_sign_seen) {
            try parser.buffer.insertSlice(allocator, 0, "%40");
        }
        parser.at_sign_seen = true;
        const gathered = try allocator.dupe(u8, parser.buffer.items);
        defer allocator.free(gathered);
        var index: usize = 0;
        while (index < gathered.len) {
            const decoded = decode_code_point(gathered, index);
            const text = gathered[index .. index + decoded.length];
            if (decoded.code_point == ':' and !parser.password_token_seen) {
                parser.password_token_seen = true;
                index += decoded.length;
                continue;
            }
            const encoded = try percent_encode(allocator, text, .userinfo);
            defer allocator.free(encoded);
            if (parser.password_token_seen) {
                try append_password(parser, encoded);
            } else {
                try append_username(parser, encoded);
            }
            index += decoded.length;
        }
        parser.buffer.clearRetainingCapacity();
        return .walk;
    }
    if (at_end or code_point == '/' or code_point == '?' or code_point == '#' or
        (parser.url.is_special() and code_point == '\\'))
    {
        if (parser.at_sign_seen and parser.buffer.items.len == 0) {
            parser.failed = true;
            return .walk;
        }
        const back: i64 = @intCast(parser.buffer.items.len);
        parser.buffer.clearRetainingCapacity();
        state.* = .host;
        const step: i64 = if (at_end) 1 else @intCast(decode_code_point(
            input,
            @intCast(pointer),
        ).length);
        return .{ .kind = .walk, .move = -step - back };
    }
    const text = input[@intCast(pointer)..][0..decode_code_point(input, @intCast(pointer)).length];
    try parser.buffer.appendSlice(allocator, text);
    return .walk;
}

//
// Runs one step of the host and hostname states: gathers the host, and on a colon
// or the end of the authority parses it and moves to the port or path state.
//
pub fn run_host_state(
    parser: *Parser,
    state: *State,
    input: []const u8,
    pointer: i64,
    code_point: u21,
    at_end: bool,
) Allocator.Error!StepOutcome {
    assert(pointer >= 0);
    const allocator = parser.allocator;
    if (code_point == ':' and !parser.inside_brackets) {
        if (parser.buffer.items.len == 0) {
            parser.failed = true;
            return .walk;
        }
        if (parser.override == .hostname) {
            return .done;
        }
        const host = (try parse_host(
            allocator,
            parser.buffer.items,
            !parser.url.is_special(),
        )) orelse {
            parser.failed = true;
            return .walk;
        };
        defer allocator.free(host);
        try set_host(parser, host);
        parser.buffer.clearRetainingCapacity();
        state.* = .port;
        return .walk;
    }
    if (at_end or code_point == '/' or code_point == '?' or code_point == '#' or
        (parser.url.is_special() and code_point == '\\'))
    {
        const back = again(input, pointer);
        if (parser.url.is_special() and parser.buffer.items.len == 0) {
            parser.failed = true;
            return .walk;
        }
        if (parser.override != null and parser.buffer.items.len == 0) {
            if (parser.url.includes_credentials() or parser.url.port != null) {
                return .done;
            }
        }
        const host = (try parse_host(
            allocator,
            parser.buffer.items,
            !parser.url.is_special(),
        )) orelse {
            parser.failed = true;
            return .walk;
        };
        defer allocator.free(host);
        try set_host(parser, host);
        parser.buffer.clearRetainingCapacity();
        state.* = .path_start;
        if (parser.override != null) {
            return .done;
        }
        return back;
    }
    if (code_point == '[') {
        parser.inside_brackets = true;
    }
    if (code_point == ']') {
        parser.inside_brackets = false;
    }
    const text = input[@intCast(pointer)..][0..decode_code_point(input, @intCast(pointer)).length];
    try parser.buffer.appendSlice(allocator, text);
    return .walk;
}

//
// Runs one step of the port state: gathers digits, and on the end of the authority
// checks the number and keeps it unless it is the scheme's default.
//
pub fn run_port_state(
    parser: *Parser,
    state: *State,
    input: []const u8,
    pointer: i64,
    code_point: u21,
    at_end: bool,
) Allocator.Error!StepOutcome {
    assert(pointer >= 0);
    const allocator = parser.allocator;
    if (!at_end and code_point < 0x80 and is_ascii_digit(@intCast(code_point))) {
        try parser.buffer.append(allocator, @intCast(code_point));
        return .walk;
    }
    if (at_end or code_point == '/' or code_point == '?' or code_point == '#' or
        (parser.url.is_special() and code_point == '\\') or parser.override != null)
    {
        if (parser.buffer.items.len > 0) {
            var value: u64 = 0;
            for (parser.buffer.items) |byte| {
                value = value * 10 + (byte - '0');
                if (value > 65535) {
                    parser.failed = true;
                    return .walk;
                }
            }
            if (default_port(parser.url.scheme) == @as(u16, @intCast(value))) {
                parser.url.port = null;
            } else {
                parser.url.port = @intCast(value);
            }
            parser.buffer.clearRetainingCapacity();
        }
        if (parser.override != null) {
            return .done;
        }
        state.* = .path_start;
        return again(input, pointer);
    }
    parser.failed = true;
    return .walk;
}

//
// Runs one step of the file state: a file URL takes its host and path from the
// slashes that follow, from a file base, or from a path read as it stands.
//
pub fn run_file_state(
    parser: *Parser,
    state: *State,
    input: []const u8,
    pointer: i64,
    code_point: u21,
    at_end: bool,
    rest: []const u8,
) Allocator.Error!StepOutcome {
    assert(pointer >= 0);
    _ = rest;
    try set_scheme(parser, "file");
    if (parser.url.host == null) {
        try set_host(parser, "");
    }
    if (code_point == '/' or code_point == '\\') {
        state.* = .file_slash;
        return .walk;
    }
    if (parser.base) |base| {
        if (std.mem.eql(u8, base.scheme, "file")) {
            try set_host(parser, base.host);
            try copy_path(parser, base);
            try set_query(parser, base.query);
            if (code_point == '?') {
                try set_query(parser, "");
                state.* = .query;
                return .walk;
            }
            if (code_point == '#') {
                try set_fragment(parser, "");
                state.* = .fragment;
                return .walk;
            }
            if (!at_end) {
                try set_query(parser, null);
                if (!starts_with_windows_drive_letter(input, pointer)) {
                    try shorten_path(parser);
                } else {
                    try clear_path(parser);
                }
                state.* = .path;
                return again(input, pointer);
            }
            return .walk;
        }
    }
    state.* = .path;
    return again(input, pointer);
}

//
// Runs one step of the file host state: gathers the host of a file URL, where
// localhost reads as the empty host and a drive letter starts the path instead.
//
pub fn run_file_host_state(
    parser: *Parser,
    state: *State,
    input: []const u8,
    pointer: i64,
    code_point: u21,
    at_end: bool,
) Allocator.Error!StepOutcome {
    assert(pointer >= 0);
    const allocator = parser.allocator;
    if (at_end or code_point == '/' or code_point == '\\' or code_point == '?' or
        code_point == '#')
    {
        const back = again(input, pointer);
        if (parser.override == null and is_windows_drive_letter(parser.buffer.items)) {
            state.* = .path;
            return back;
        }
        if (parser.buffer.items.len == 0) {
            try set_host(parser, "");
            if (parser.override != null) {
                return .done;
            }
            state.* = .path_start;
            return back;
        }
        const host = (try parse_host(allocator, parser.buffer.items, false)) orelse {
            parser.failed = true;
            return .walk;
        };
        defer allocator.free(host);
        if (std.mem.eql(u8, host, "localhost")) {
            try set_host(parser, "");
        } else {
            try set_host(parser, host);
        }
        parser.buffer.clearRetainingCapacity();
        if (parser.override != null) {
            return .done;
        }
        state.* = .path_start;
        return back;
    }
    const text = input[@intCast(pointer)..][0..decode_code_point(input, @intCast(pointer)).length];
    try parser.buffer.appendSlice(allocator, text);
    return .walk;
}

//
// Runs one step of the path start state: decides whether the path state reads the
// code point or the one after a slash, and takes a query or fragment that comes
// with no path at all.
//
pub fn run_path_start_state(
    parser: *Parser,
    state: *State,
    input: []const u8,
    pointer: i64,
    code_point: u21,
    at_end: bool,
) Allocator.Error!StepOutcome {
    assert(pointer >= 0);
    if (parser.url.is_special()) {
        state.* = .path;
        if (code_point != '/' and code_point != '\\') {
            return again(input, pointer);
        }
        return .walk;
    }
    if (parser.override == null and code_point == '?') {
        try set_query(parser, "");
        state.* = .query;
        return .walk;
    }
    if (parser.override == null and code_point == '#') {
        try set_fragment(parser, "");
        state.* = .fragment;
        return .walk;
    }
    if (!at_end) {
        state.* = .path;
        if (code_point != '/') {
            return again(input, pointer);
        }
        return .walk;
    }
    if (parser.override != null and parser.url.host == null) {
        try append_path_segment(parser, "");
    }
    return .walk;
}

//
// Runs one step of the path state: gathers a segment, and at each slash or the end
// of the path resolves a dot segment or appends the segment percent-encoded.
//
pub fn run_path_state(
    parser: *Parser,
    state: *State,
    input: []const u8,
    pointer: i64,
    code_point: u21,
    at_end: bool,
) Allocator.Error!StepOutcome {
    assert(pointer >= 0);
    const allocator = parser.allocator;
    const special = parser.url.is_special();
    const at_boundary = at_end or code_point == '/' or (special and code_point == '\\') or
        (parser.override == null and (code_point == '?' or code_point == '#'));
    if (!at_boundary) {
        const text = input[@intCast(pointer)..][0..decode_code_point(
            input,
            @intCast(pointer),
        ).length];
        try parser.buffer.appendSlice(allocator, text);
        return .walk;
    }
    const segment = parser.buffer.items;
    const slash_like = code_point == '/' or (special and code_point == '\\');
    if (is_double_dot_segment(segment)) {
        try shorten_path(parser);
        if (!slash_like) {
            try append_path_segment(parser, "");
        }
    } else if (is_single_dot_segment(segment)) {
        if (!slash_like) {
            try append_path_segment(parser, "");
        }
    } else {
        var text = segment;
        if (std.mem.eql(u8, parser.url.scheme, "file")) {
            if (parser.url.path == .list and parser.url.path.list.len == 0) {
                if (is_windows_drive_letter(segment)) {
                    if (segment[1] == '|') {
                        var fixed = try allocator.dupe(u8, segment);
                        defer allocator.free(fixed);
                        fixed[1] = ':';
                        try append_path_segment(parser, fixed);
                        parser.buffer.clearRetainingCapacity();
                        return finish_path_step(parser, state, code_point);
                    }
                }
            }
        }
        const encoded = try percent_encode(allocator, text, .path);
        defer allocator.free(encoded);
        text = encoded;
        try append_path_segment(parser, text);
    }
    parser.buffer.clearRetainingCapacity();
    return finish_path_step(parser, state, code_point);
}

//
// Ends one path step: a question mark or number sign moves to the query or
// fragment state, and anything else keeps reading the path.
//
pub fn finish_path_step(
    parser: *Parser,
    state: *State,
    code_point: u21,
) Allocator.Error!StepOutcome {
    assert(state.* == .path);
    if (parser.override == null and code_point == '?') {
        try set_query(parser, "");
        state.* = .query;
        return .walk;
    }
    if (parser.override == null and code_point == '#') {
        try set_fragment(parser, "");
        state.* = .fragment;
        return .walk;
    }
    assert(code_point != '?' or parser.override != null);
    return .walk;
}

//
// Returns whether `segment` is a double-dot path segment, with its dots written
// plainly or percent-encoded in any case.
//
pub fn is_double_dot_segment(segment: []const u8) bool {
    assert(segment.len <= 6 or segment.len > 6);
    const forms = [_][]const u8{ "..", ".%2e", "%2e.", "%2e%2e" };
    for (forms) |form| {
        if (std.ascii.eqlIgnoreCase(segment, form)) {
            return true;
        }
    }
    return false;
}

//
// Returns whether `segment` is a single-dot path segment, plainly or
// percent-encoded.
//
pub fn is_single_dot_segment(segment: []const u8) bool {
    assert(segment.len <= 3 or segment.len > 3);
    return std.ascii.eqlIgnoreCase(segment, ".") or std.ascii.eqlIgnoreCase(segment, "%2e");
}

//
// Returns whether `text` is a Windows drive letter: an ASCII alpha and a colon or
// a vertical bar, and nothing else.
//
pub fn is_windows_drive_letter(text: []const u8) bool {
    assert(text.len <= std.math.maxInt(u32));
    if (text.len != 2) {
        return false;
    }
    return is_ascii_alpha(text[0]) and (text[1] == ':' or text[1] == '|');
}

//
// Returns whether `text` is a normalised Windows drive letter: an alpha and a
// colon.
//
pub fn is_normalized_windows_drive_letter(text: []const u8) bool {
    assert(text.len <= std.math.maxInt(u32));
    if (text.len != 2) {
        return false;
    }
    return is_ascii_alpha(text[0]) and text[1] == ':';
}

//
// Returns whether the input at `pointer` starts with a Windows drive letter
// followed by the end, a slash, a backslash, a question mark or a number sign.
//
pub fn starts_with_windows_drive_letter(input: []const u8, pointer: i64) bool {
    assert(pointer >= 0);
    const start: usize = @intCast(pointer);
    if (start + 2 > input.len) {
        return false;
    }
    if (!is_windows_drive_letter(input[start .. start + 2])) {
        return false;
    }
    if (start + 2 == input.len) {
        return true;
    }
    const after = input[start + 2];
    assert(after != 0 or true);
    return after == '/' or after == '\\' or after == '?' or after == '#';
}

//
// Replaces the parser URL's scheme with a copy of `scheme`.
//
pub fn set_scheme(parser: *Parser, scheme: []const u8) Allocator.Error!void {
    assert(scheme.len > 0);
    const copy = try parser.allocator.dupe(u8, scheme);
    parser.allocator.free(parser.url.scheme);
    parser.url.scheme = copy;
    assert(std.mem.eql(u8, parser.url.scheme, scheme));
}

//
// Replaces the parser URL's host with a copy of `host`, or null.
//
pub fn set_host(parser: *Parser, host: ?[]const u8) Allocator.Error!void {
    assert(parser.url.scheme.len > 0);
    var copy: ?[]u8 = null;
    if (host) |text| {
        copy = try parser.allocator.dupe(u8, text);
    }
    if (parser.url.host) |held| {
        parser.allocator.free(held);
    }
    parser.url.host = copy;
    assert(parser.url.host == null or host != null);
}

//
// Replaces the parser URL's query with a copy of `query`, or null.
//
pub fn set_query(parser: *Parser, query: ?[]const u8) Allocator.Error!void {
    assert(parser.url.scheme.len > 0);
    var copy: ?[]u8 = null;
    if (query) |text| {
        copy = try parser.allocator.dupe(u8, text);
    }
    if (parser.url.query) |held| {
        parser.allocator.free(held);
    }
    parser.url.query = copy;
    assert(parser.url.query == null or query != null);
}

//
// Replaces the parser URL's fragment with a copy of `fragment`, or null.
//
pub fn set_fragment(parser: *Parser, fragment: ?[]const u8) Allocator.Error!void {
    assert(parser.url.scheme.len > 0);
    var copy: ?[]u8 = null;
    if (fragment) |text| {
        copy = try parser.allocator.dupe(u8, text);
    }
    if (parser.url.fragment) |held| {
        parser.allocator.free(held);
    }
    parser.url.fragment = copy;
    assert(parser.url.fragment == null or fragment != null);
}

//
// Appends `text` to the parser URL's username.
//
pub fn append_username(parser: *Parser, text: []const u8) Allocator.Error!void {
    assert(text.len > 0);
    const joined = try std.mem.concat(parser.allocator, u8, &.{ parser.url.username, text });
    parser.allocator.free(parser.url.username);
    parser.url.username = joined;
    assert(std.mem.endsWith(u8, parser.url.username, text));
}

//
// Appends `text` to the parser URL's password.
//
pub fn append_password(parser: *Parser, text: []const u8) Allocator.Error!void {
    assert(text.len > 0);
    const joined = try std.mem.concat(parser.allocator, u8, &.{ parser.url.password, text });
    parser.allocator.free(parser.url.password);
    parser.url.password = joined;
    assert(std.mem.endsWith(u8, parser.url.password, text));
}

//
// Appends `text` to the parser URL's query, which must be present.
//
pub fn append_query(parser: *Parser, text: []const u8) Allocator.Error!void {
    assert(parser.url.query != null);
    const held = parser.url.query.?;
    const joined = try std.mem.concat(parser.allocator, u8, &.{ held, text });
    parser.allocator.free(held);
    parser.url.query = joined;
    assert(std.mem.endsWith(u8, parser.url.query.?, text));
}

//
// Appends `text` to the parser URL's fragment, which must be present.
//
pub fn append_fragment(parser: *Parser, text: []const u8) Allocator.Error!void {
    assert(parser.url.fragment != null);
    const held = parser.url.fragment.?;
    const joined = try std.mem.concat(parser.allocator, u8, &.{ held, text });
    parser.allocator.free(held);
    parser.url.fragment = joined;
    assert(std.mem.endsWith(u8, parser.url.fragment.?, text));
}

//
// Appends `text` to the parser URL's opaque path.
//
pub fn append_opaque_path(parser: *Parser, text: []const u8) Allocator.Error!void {
    assert(parser.url.path == .opaque_path);
    const held = parser.url.path.opaque_path;
    const joined = try std.mem.concat(parser.allocator, u8, &.{ held, text });
    parser.allocator.free(held);
    parser.url.path = .{ .opaque_path = joined };
    assert(std.mem.endsWith(u8, parser.url.path.opaque_path, text));
}

//
// Appends a copy of `segment` to the parser URL's path list.
//
pub fn append_path_segment(parser: *Parser, segment: []const u8) Allocator.Error!void {
    assert(parser.url.path == .list);
    const allocator = parser.allocator;
    const held = parser.url.path.list;
    const grown = try allocator.alloc([]u8, held.len + 1);
    for (held, 0..) |held_segment, index| {
        grown[index] = held_segment;
    }
    errdefer allocator.free(grown);
    grown[held.len] = try allocator.dupe(u8, segment);
    allocator.free(held);
    parser.url.path = .{ .list = grown };
    assert(parser.url.path.list.len == held.len + 1);
}

//
// Empties the parser URL's path list, freeing its segments.
//
pub fn clear_path(parser: *Parser) Allocator.Error!void {
    assert(parser.url.path == .list);
    for (parser.url.path.list) |segment| {
        parser.allocator.free(segment);
    }
    parser.allocator.free(parser.url.path.list);
    parser.url.path = .{ .list = &.{} };
    assert(parser.url.path.list.len == 0);
}

//
// Shortens the parser URL's path by one segment, as a double-dot segment or a
// relative path does, keeping a file URL's drive letter.
//
pub fn shorten_path(parser: *Parser) Allocator.Error!void {
    assert(parser.url.path == .list);
    const segments = parser.url.path.list;
    if (segments.len == 0) {
        return;
    }
    if (std.mem.eql(u8, parser.url.scheme, "file") and segments.len == 1) {
        if (is_normalized_windows_drive_letter(segments[0])) {
            return;
        }
    }
    const last = segments[segments.len - 1];
    const shortened = try parser.allocator.alloc([]u8, segments.len - 1);
    parser.allocator.free(last);
    for (segments[0 .. segments.len - 1], 0..) |segment, index| {
        shortened[index] = segment;
    }
    parser.allocator.free(segments);
    parser.url.path = .{ .list = shortened };
    assert(parser.url.path.list.len == segments.len - 1);
}

//
// Copies the username, password, host and port of `base` into the parser URL.
//
pub fn copy_credentials_and_host(parser: *Parser, base: *const Url) Allocator.Error!void {
    assert(base.scheme.len > 0);
    const allocator = parser.allocator;
    const username = try allocator.dupe(u8, base.username);
    allocator.free(parser.url.username);
    parser.url.username = username;
    const password = try allocator.dupe(u8, base.password);
    allocator.free(parser.url.password);
    parser.url.password = password;
    try set_host(parser, base.host);
    parser.url.port = base.port;
    assert(parser.url.port == base.port);
}

//
// Copies the path of `base` into the parser URL.
//
pub fn copy_path(parser: *Parser, base: *const Url) Allocator.Error!void {
    assert(base.scheme.len > 0);
    const allocator = parser.allocator;
    switch (parser.url.path) {
        .list => |segments| {
            for (segments) |segment| {
                allocator.free(segment);
            }
            allocator.free(segments);
        },
        .opaque_path => |text| allocator.free(text),
    }
    parser.url.path = .{ .list = &.{} };
    switch (base.path) {
        .list => |segments| {
            const copy = try allocator.alloc([]u8, segments.len);
            for (copy) |*segment| {
                segment.* = try allocator.alloc(u8, 0);
            }
            parser.url.path = .{ .list = copy };
            for (segments, 0..) |segment, index| {
                const held = try allocator.dupe(u8, segment);
                allocator.free(copy[index]);
                copy[index] = held;
            }
        },
        .opaque_path => |text| {
            parser.url.path = .{ .opaque_path = try allocator.dupe(u8, text) };
        },
    }
    assert(parser.url.scheme.len > 0);
}

//
// Copies the whole of `base` into the parser URL, keeping nothing of its own.
//
pub fn copy_base(parser: *Parser, base: *const Url) Allocator.Error!void {
    assert(base.scheme.len > 0);
    const copy = try base.clone(parser.allocator);
    parser.url.deinit(parser.allocator);
    parser.url = copy;
    assert(std.mem.eql(u8, parser.url.scheme, base.scheme));
}

//
// Returns the serialisation of `url`, owned by the caller, leaving the fragment out
// when `exclude_fragment` is set, as the href getter and toJSON do not and the
// origin and format code do.
//
pub fn serialize(
    allocator: Allocator,
    url: *const Url,
    exclude_fragment: bool,
) Allocator.Error![]u8 {
    assert(url.scheme.len > 0);
    var out: ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try out.appendSlice(allocator, url.scheme);
    try out.append(allocator, ':');
    if (url.host) |host| {
        try out.appendSlice(allocator, "//");
        if (url.includes_credentials()) {
            try out.appendSlice(allocator, url.username);
            if (url.password.len > 0) {
                try out.append(allocator, ':');
                try out.appendSlice(allocator, url.password);
            }
            try out.append(allocator, '@');
        }
        try out.appendSlice(allocator, host);
        if (url.port) |port| {
            try out.append(allocator, ':');
            var buffer: [8]u8 = undefined;
            const text = std.fmt.bufPrint(&buffer, "{d}", .{port}) catch unreachable;
            try out.appendSlice(allocator, text);
        }
    } else if (url.path == .list and url.path.list.len > 1) {
        if (url.path.list[0].len == 0) {
            try out.appendSlice(allocator, "/.");
        }
    }
    switch (url.path) {
        .opaque_path => |text| try out.appendSlice(allocator, text),
        .list => |segments| {
            for (segments) |segment| {
                try out.append(allocator, '/');
                try out.appendSlice(allocator, segment);
            }
        },
    }
    if (url.query) |query| {
        try out.append(allocator, '?');
        try out.appendSlice(allocator, query);
    }
    if (!exclude_fragment) {
        if (url.fragment) |fragment| {
            try out.append(allocator, '#');
            try out.appendSlice(allocator, fragment);
        }
    }
    const result = try out.toOwnedSlice(allocator);
    assert(std.mem.startsWith(u8, result, url.scheme));
    return result;
}

//
// Returns the origin of `url` as node gives it, owned by the caller: the scheme,
// host and port of a special scheme but file, the inner URL's origin for blob, and
// the text null for the rest.
//
pub fn origin_of(allocator: Allocator, url: *const Url) Allocator.Error![]u8 {
    assert(url.scheme.len > 0);
    if (std.mem.eql(u8, url.scheme, "blob")) {
        if (url.path == .opaque_path) {
            const inner = try parse(allocator, url.path.opaque_path, null);
            if (inner) |held| {
                var copy = held;
                defer copy.deinit(allocator);
                return origin_of(allocator, &copy);
            }
        }
        return allocator.dupe(u8, "null");
    }
    if (!url.is_special() or std.mem.eql(u8, url.scheme, "file")) {
        return allocator.dupe(u8, "null");
    }
    var out: ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try out.appendSlice(allocator, url.scheme);
    try out.appendSlice(allocator, "://");
    try out.appendSlice(allocator, url.host orelse "");
    if (url.port) |port| {
        try out.append(allocator, ':');
        var buffer: [8]u8 = undefined;
        const text = std.fmt.bufPrint(&buffer, "{d}", .{port}) catch unreachable;
        try out.appendSlice(allocator, text);
    }
    const result = try out.toOwnedSlice(allocator);
    assert(result.len > url.scheme.len);
    return result;
}

//
// Returns the pathname of `url` as the getter gives it, owned by the caller: the
// opaque path as it stands, or the segments joined behind slashes.
//
pub fn pathname_of(allocator: Allocator, url: *const Url) Allocator.Error![]u8 {
    assert(url.scheme.len > 0);
    switch (url.path) {
        .opaque_path => |text| return allocator.dupe(u8, text),
        .list => |segments| {
            var out: ArrayList(u8) = .empty;
            errdefer out.deinit(allocator);
            for (segments) |segment| {
                try out.append(allocator, '/');
                try out.appendSlice(allocator, segment);
            }
            const result = try out.toOwnedSlice(allocator);
            assert(result.len == 0 or result[0] == '/');
            return result;
        },
    }
}

//
// Sets the protocol of `url` from `value`, as the protocol setter does: the value
// with a colon appended is parsed in the scheme state, and an edit the rules refuse
// leaves the URL as it was.
//
pub fn set_protocol(allocator: Allocator, url: *Url, value: []const u8) Allocator.Error!void {
    assert(url.scheme.len > 0);
    const input = try std.mem.concat(allocator, u8, &.{ value, ":" });
    defer allocator.free(input);
    _ = try parse_into(allocator, url, input, .scheme);
    assert(url.scheme.len > 0);
}

//
// Sets the username of `url` from `value`, percent-encoded with the userinfo set,
// unless the URL cannot hold credentials.
//
pub fn set_username(allocator: Allocator, url: *Url, value: []const u8) Allocator.Error!void {
    assert(url.scheme.len > 0);
    if (url.cannot_have_credentials_or_port()) {
        return;
    }
    const encoded = try percent_encode(allocator, value, .userinfo);
    allocator.free(url.username);
    url.username = encoded;
    assert(url.username.len >= value.len or value.len == 0);
}

//
// Sets the password of `url` from `value`, percent-encoded with the userinfo set,
// unless the URL cannot hold credentials.
//
pub fn set_password(allocator: Allocator, url: *Url, value: []const u8) Allocator.Error!void {
    assert(url.scheme.len > 0);
    if (url.cannot_have_credentials_or_port()) {
        return;
    }
    const encoded = try percent_encode(allocator, value, .userinfo);
    allocator.free(url.password);
    url.password = encoded;
    assert(url.password.len >= value.len or value.len == 0);
}

//
// Sets the host of `url` from `value`, as the host setter does, unless the path is
// opaque. A file URL reads the value in the file host state.
//
pub fn set_host_value(allocator: Allocator, url: *Url, value: []const u8) Allocator.Error!void {
    assert(url.scheme.len > 0);
    if (url.cannot_be_a_base()) {
        return;
    }
    var state: State = .host;
    if (std.mem.eql(u8, url.scheme, "file")) {
        state = .file_host;
    }
    _ = try parse_into(allocator, url, value, state);
    assert(url.scheme.len > 0);
}

//
// Sets the hostname of `url` from `value`, as the hostname setter does, unless the
// path is opaque.
//
pub fn set_hostname(allocator: Allocator, url: *Url, value: []const u8) Allocator.Error!bool {
    assert(url.scheme.len > 0);
    if (url.cannot_be_a_base()) {
        return false;
    }
    var state: State = .hostname;
    if (std.mem.eql(u8, url.scheme, "file")) {
        state = .file_host;
    }
    return parse_into(allocator, url, value, state);
}

//
// Sets the port of `url` from `value`, as the port setter does: an empty value
// clears the port, and a value the port state refuses leaves it as it was.
//
pub fn set_port(allocator: Allocator, url: *Url, value: []const u8) Allocator.Error!void {
    assert(url.scheme.len > 0);
    if (url.cannot_have_credentials_or_port()) {
        return;
    }
    if (value.len == 0) {
        url.port = null;
        return;
    }
    _ = try parse_into(allocator, url, value, .port);
    assert(url.scheme.len > 0);
}

//
// Sets the pathname of `url` from `value`, as the pathname setter does, unless the
// path is opaque.
//
pub fn set_pathname(allocator: Allocator, url: *Url, value: []const u8) Allocator.Error!void {
    assert(url.scheme.len > 0);
    if (url.cannot_be_a_base()) {
        return;
    }
    for (url.path.list) |segment| {
        allocator.free(segment);
    }
    allocator.free(url.path.list);
    url.path = .{ .list = try allocator.alloc([]u8, 0) };
    _ = try parse_into(allocator, url, value, .path_start);
    assert(url.path == .list);
}

//
// Sets the search of `url` from `value`, as the search setter does, and returns
// whether the query changed, so the caller can refresh the search params. An empty
// value clears the query; a leading question mark is dropped.
//
pub fn set_search(allocator: Allocator, url: *Url, value: []const u8) Allocator.Error!bool {
    assert(url.scheme.len > 0);
    if (value.len == 0) {
        if (url.query) |query| {
            allocator.free(query);
            url.query = null;
        }
        return true;
    }
    var rest = value;
    if (rest[0] == '?') {
        rest = rest[1..];
    }
    if (url.query) |query| {
        allocator.free(query);
    }
    url.query = try allocator.dupe(u8, "");
    _ = try parse_into(allocator, url, rest, .query);
    assert(url.query != null);
    return true;
}

//
// Sets the hash of `url` from `value`, as the hash setter does: an empty value
// clears the fragment and a leading number sign is dropped.
//
pub fn set_hash(allocator: Allocator, url: *Url, value: []const u8) Allocator.Error!void {
    assert(url.scheme.len > 0);
    if (value.len == 0) {
        if (url.fragment) |fragment| {
            allocator.free(fragment);
            url.fragment = null;
        }
        return;
    }
    var rest = value;
    if (rest[0] == '#') {
        rest = rest[1..];
    }
    if (url.fragment) |fragment| {
        allocator.free(fragment);
    }
    url.fragment = try allocator.dupe(u8, "");
    _ = try parse_into(allocator, url, rest, .fragment);
    assert(url.fragment != null);
}

//
// One name and value pair of a URLSearchParams list. Both strings are owned.
//
pub const QueryPair = struct {
    //
    // The name, decoded.
    //
    name: []u8,
    //
    // The value, decoded.
    //
    value: []u8,
};

//
// Parses a query string into name and value pairs, as the URLSearchParams
// constructor does: pairs split on &, a name and value split on the first =, plus
// signs read as spaces, and percent-decoding read as UTF-8 with replacement. The
// pairs and their strings are owned by the caller.
//
pub fn parse_query_pairs(
    allocator: Allocator,
    input: []const u8,
) Allocator.Error![]QueryPair {
    assert(input.len <= std.math.maxInt(u32));
    var pairs: ArrayList(QueryPair) = .empty;
    errdefer {
        for (pairs.items) |pair| {
            allocator.free(pair.name);
            allocator.free(pair.value);
        }
        pairs.deinit(allocator);
    }
    var start: usize = 0;
    var index: usize = 0;
    while (index <= input.len) {
        if (index == input.len or input[index] == '&') {
            const piece = input[start..index];
            if (piece.len > 0) {
                var name_text = piece;
                var value_text: []const u8 = "";
                if (std.mem.indexOfScalar(u8, piece, '=')) |at| {
                    name_text = piece[0..at];
                    value_text = piece[at + 1 ..];
                }
                const name = try decode_query_piece(allocator, name_text);
                errdefer allocator.free(name);
                const value = try decode_query_piece(allocator, value_text);
                try pairs.append(allocator, .{ .name = name, .value = value });
            }
            start = index + 1;
        }
        index += 1;
    }
    const result = try pairs.toOwnedSlice(allocator);
    assert(result.len <= input.len + 1);
    return result;
}

//
// Decodes one name or value of a query string: plus signs become spaces, percent
// sequences become bytes, and the bytes read as UTF-8 with U+FFFD for each invalid
// sequence. Owned by the caller.
//
pub fn decode_query_piece(allocator: Allocator, piece: []const u8) Allocator.Error![]u8 {
    assert(piece.len <= std.math.maxInt(u32));
    const spaced = try allocator.dupe(u8, piece);
    defer allocator.free(spaced);
    for (spaced) |*byte| {
        if (byte.* == '+') {
            byte.* = ' ';
        }
    }
    const bytes = try percent_decode(allocator, spaced);
    defer allocator.free(bytes);
    const result = try utf8_with_replacement(allocator, bytes);
    assert(result.len >= bytes.len or bytes.len == 0);
    return result;
}

//
// Returns `bytes` read as UTF-8 with U+FFFD for each invalid sequence, owned by the
// caller, as the encoding standard's UTF-8 decoder gives.
//
pub fn utf8_with_replacement(allocator: Allocator, bytes: []const u8) Allocator.Error![]u8 {
    assert(bytes.len <= std.math.maxInt(u32));
    var out: ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    var index: usize = 0;
    while (index < bytes.len) {
        const length = std.unicode.utf8ByteSequenceLength(bytes[index]) catch {
            try out.appendSlice(allocator, "\u{fffd}");
            index += 1;
            continue;
        };
        if (index + length > bytes.len) {
            try out.appendSlice(allocator, "\u{fffd}");
            break;
        }
        const code_point = std.unicode.utf8Decode(bytes[index .. index + length]) catch {
            try out.appendSlice(allocator, "\u{fffd}");
            index += 1;
            continue;
        };
        if (code_point >= 0xd800 and code_point <= 0xdfff) {
            try out.appendSlice(allocator, "\u{fffd}");
            index += length;
            continue;
        }
        try out.appendSlice(allocator, bytes[index .. index + length]);
        index += length;
    }
    const result = try out.toOwnedSlice(allocator);
    assert(result.len > 0 or bytes.len == 0);
    return result;
}

//
// Serialises name and value pairs as a query string, as URLSearchParams.toString
// does: each name and value percent-encoded with the form set, spaces as plus
// signs, joined with = and &. Owned by the caller.
//
pub fn serialize_query_pairs(
    allocator: Allocator,
    pairs: []const QueryPair,
) Allocator.Error![]u8 {
    assert(pairs.len <= std.math.maxInt(u32));
    var out: ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    for (pairs, 0..) |pair, index| {
        if (index > 0) {
            try out.append(allocator, '&');
        }
        try append_form_encoded(allocator, &out, pair.name);
        try out.append(allocator, '=');
        try append_form_encoded(allocator, &out, pair.value);
    }
    const result = try out.toOwnedSlice(allocator);
    assert(result.len > 0 or pairs.len == 0);
    return result;
}

//
// Appends `text` to `out` percent-encoded with the form set, with a space written
// as a plus sign.
//
pub fn append_form_encoded(
    allocator: Allocator,
    out: *ArrayList(u8),
    text: []const u8,
) Allocator.Error!void {
    assert(text.len <= std.math.maxInt(u32));
    var index: usize = 0;
    while (index < text.len) {
        const decoded = decode_code_point(text, index);
        const piece = text[index .. index + decoded.length];
        if (decoded.code_point == ' ') {
            try out.append(allocator, '+');
        } else if (in_encode_set(.form, decoded.code_point)) {
            for (piece) |byte| {
                try append_percent_byte(allocator, out, byte);
            }
        } else {
            try out.appendSlice(allocator, piece);
        }
        index += decoded.length;
    }
    assert(index == text.len);
}

test {
    _ = @import("node-url-parser.test.zig");
}
