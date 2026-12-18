//
// Provides the pure HTTP/1.1 core the node:http module is built on: the
// method and status code tables Node.js v26.15.0 exposes, header name and
// value validation from lib/_http_common.js and lib/_http_outgoing.js, an
// incremental parser for requests and responses that follows the llhttp
// behaviour Node.js ships, the known-field merge classification from
// lib/_http_incoming.js, and serializer helpers for start lines, header
// blocks, chunks and trailers. The file imports only the Zig standard
// library and no part of the jsn runtime, so it compiles into the
// freestanding runtime image: it uses no threads, no file system and no
// input or output, and it allocates only through an allocator a caller
// passes in. Parser events carry owned copies, so a caller may keep a head,
// a body chunk or trailers after feeding more bytes, and frees each event
// with event_deinit. Exactness limits against llhttp are recorded at the
// places they apply: a small number of parse failure reasons are
// approximations of the llhttp reason for the same input, the lenient mode
// covers only part of llhttp's lenient flags, and header validation works
// on bytes, so the module layer checks JavaScript code points above 255
// before encoding a value as latin1 bytes.
//
const std = @import("std");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;

//
// Lists the request methods Node.js v26.15.0 exposes as http.METHODS, in
// the sorted order http.METHODS carries. The parser accepts exactly these
// methods in a request line, as llhttp does, and the module layer exposes
// the list to JavaScript in this order.
//
pub const methods = [_][]const u8{
    "ACL",
    "BIND",
    "CHECKOUT",
    "CONNECT",
    "COPY",
    "DELETE",
    "GET",
    "HEAD",
    "LINK",
    "LOCK",
    "M-SEARCH",
    "MERGE",
    "MKACTIVITY",
    "MKCALENDAR",
    "MKCOL",
    "MOVE",
    "NOTIFY",
    "OPTIONS",
    "PATCH",
    "POST",
    "PROPFIND",
    "PROPPATCH",
    "PURGE",
    "PUT",
    "QUERY",
    "REBIND",
    "REPORT",
    "SEARCH",
    "SOURCE",
    "SUBSCRIBE",
    "TRACE",
    "UNBIND",
    "UNLINK",
    "UNLOCK",
    "UNSUBSCRIBE",
};

//
// Holds one entry of the status code table: the numeric code and the reason
// phrase Node.js pairs with it. The serializer uses the phrase when a caller
// gives no status message of its own, and the module layer builds
// http.STATUS_CODES from the table.
//
pub const StatusCode = struct {
    //
    // The three digit status code, such as 200 or 404.
    //
    code: u16,

    //
    // The reason phrase for the code, such as "OK" or "Not Found".
    //
    text: []const u8,
};

//
// Lists the 63 status codes and reason phrases Node.js v26.15.0 exposes as
// http.STATUS_CODES, in ascending code order. A code absent from the table
// has no standard phrase, which status_text reports as null.
//
pub const status_codes = [_]StatusCode{
    .{
        .code = 100,
        .text = "Continue",
    },
    .{
        .code = 101,
        .text = "Switching Protocols",
    },
    .{
        .code = 102,
        .text = "Processing",
    },
    .{
        .code = 103,
        .text = "Early Hints",
    },
    .{
        .code = 200,
        .text = "OK",
    },
    .{
        .code = 201,
        .text = "Created",
    },
    .{
        .code = 202,
        .text = "Accepted",
    },
    .{
        .code = 203,
        .text = "Non-Authoritative Information",
    },
    .{
        .code = 204,
        .text = "No Content",
    },
    .{
        .code = 205,
        .text = "Reset Content",
    },
    .{
        .code = 206,
        .text = "Partial Content",
    },
    .{
        .code = 207,
        .text = "Multi-Status",
    },
    .{
        .code = 208,
        .text = "Already Reported",
    },
    .{
        .code = 226,
        .text = "IM Used",
    },
    .{
        .code = 300,
        .text = "Multiple Choices",
    },
    .{
        .code = 301,
        .text = "Moved Permanently",
    },
    .{
        .code = 302,
        .text = "Found",
    },
    .{
        .code = 303,
        .text = "See Other",
    },
    .{
        .code = 304,
        .text = "Not Modified",
    },
    .{
        .code = 305,
        .text = "Use Proxy",
    },
    .{
        .code = 307,
        .text = "Temporary Redirect",
    },
    .{
        .code = 308,
        .text = "Permanent Redirect",
    },
    .{
        .code = 400,
        .text = "Bad Request",
    },
    .{
        .code = 401,
        .text = "Unauthorized",
    },
    .{
        .code = 402,
        .text = "Payment Required",
    },
    .{
        .code = 403,
        .text = "Forbidden",
    },
    .{
        .code = 404,
        .text = "Not Found",
    },
    .{
        .code = 405,
        .text = "Method Not Allowed",
    },
    .{
        .code = 406,
        .text = "Not Acceptable",
    },
    .{
        .code = 407,
        .text = "Proxy Authentication Required",
    },
    .{
        .code = 408,
        .text = "Request Timeout",
    },
    .{
        .code = 409,
        .text = "Conflict",
    },
    .{
        .code = 410,
        .text = "Gone",
    },
    .{
        .code = 411,
        .text = "Length Required",
    },
    .{
        .code = 412,
        .text = "Precondition Failed",
    },
    .{
        .code = 413,
        .text = "Payload Too Large",
    },
    .{
        .code = 414,
        .text = "URI Too Long",
    },
    .{
        .code = 415,
        .text = "Unsupported Media Type",
    },
    .{
        .code = 416,
        .text = "Range Not Satisfiable",
    },
    .{
        .code = 417,
        .text = "Expectation Failed",
    },
    .{
        .code = 418,
        .text = "I'm a Teapot",
    },
    .{
        .code = 421,
        .text = "Misdirected Request",
    },
    .{
        .code = 422,
        .text = "Unprocessable Entity",
    },
    .{
        .code = 423,
        .text = "Locked",
    },
    .{
        .code = 424,
        .text = "Failed Dependency",
    },
    .{
        .code = 425,
        .text = "Too Early",
    },
    .{
        .code = 426,
        .text = "Upgrade Required",
    },
    .{
        .code = 428,
        .text = "Precondition Required",
    },
    .{
        .code = 429,
        .text = "Too Many Requests",
    },
    .{
        .code = 431,
        .text = "Request Header Fields Too Large",
    },
    .{
        .code = 451,
        .text = "Unavailable For Legal Reasons",
    },
    .{
        .code = 500,
        .text = "Internal Server Error",
    },
    .{
        .code = 501,
        .text = "Not Implemented",
    },
    .{
        .code = 502,
        .text = "Bad Gateway",
    },
    .{
        .code = 503,
        .text = "Service Unavailable",
    },
    .{
        .code = 504,
        .text = "Gateway Timeout",
    },
    .{
        .code = 505,
        .text = "HTTP Version Not Supported",
    },
    .{
        .code = 506,
        .text = "Variant Also Negotiates",
    },
    .{
        .code = 507,
        .text = "Insufficient Storage",
    },
    .{
        .code = 508,
        .text = "Loop Detected",
    },
    .{
        .code = 509,
        .text = "Bandwidth Limit Exceeded",
    },
    .{
        .code = 510,
        .text = "Not Extended",
    },
    .{
        .code = 511,
        .text = "Network Authentication Required",
    },
};

//
// Records the default limit on the bytes of one message head, start line
// and header lines together, matching Node.js --max-http-header-size and
// http.maxHeaderSize in v26.15.0. A head larger than the limit fails with
// the llhttp header overflow reason.
//
pub const max_header_size_default: u32 = 16384;

//
// Records the default limit on header pairs a parser collects for one
// message. Node.js collects at most 2000 entries of its flat name and value
// array by default, which is 1000 pairs, and drops later pairs from the
// collected list while still using them for body framing; this core follows
// that behaviour with the pair count stated directly.
//
pub const max_header_pairs_default: u32 = 1000;

//
// Records which bytes may appear in an HTTP token, indexed by byte value.
// The table is the validTokenChars table from lib/_http_common.js, which
// encodes the RFC 7230 token characters: letters, digits and the symbols
// ! # $ % & ' * + - . ^ _ ` | ~. Header names and methods are tokens, so
// check_is_http_token reads this table for every byte.
//
pub const valid_token_chars = [256]bool{
    false, false, false, false, false, false, false, false,
    false, false, false, false, false, false, false, false,
    false, false, false, false, false, false, false, false,
    false, false, false, false, false, false, false, false,
    false, true,  false, true,  true,  true,  true,  true,
    false, false, true,  true,  false, true,  true,  false,
    true,  true,  true,  true,  true,  true,  true,  true,
    true,  true,  false, false, false, false, false, false,
    false, true,  true,  true,  true,  true,  true,  true,
    true,  true,  true,  true,  true,  true,  true,  true,
    true,  true,  true,  true,  true,  true,  true,  true,
    true,  true,  true,  false, false, false, true,  true,
    true,  true,  true,  true,  true,  true,  true,  true,
    true,  true,  true,  true,  true,  true,  true,  true,
    true,  true,  true,  true,  true,  true,  true,  true,
    true,  true,  true,  false, true,  false, true,  false,
    false, false, false, false, false, false, false, false,
    false, false, false, false, false, false, false, false,
    false, false, false, false, false, false, false, false,
    false, false, false, false, false, false, false, false,
    false, false, false, false, false, false, false, false,
    false, false, false, false, false, false, false, false,
    false, false, false, false, false, false, false, false,
    false, false, false, false, false, false, false, false,
    false, false, false, false, false, false, false, false,
    false, false, false, false, false, false, false, false,
    false, false, false, false, false, false, false, false,
    false, false, false, false, false, false, false, false,
    false, false, false, false, false, false, false, false,
    false, false, false, false, false, false, false, false,
    false, false, false, false, false, false, false, false,
    false, false, false, false, false, false, false, false,
};

//
// Returns the reason phrase Node.js pairs with a status code, or null when
// the code is absent from http.STATUS_CODES. The serializer and the module
// layer use the result as the default status message.
//
pub fn status_text(code: u16) ?[]const u8 {
    assert(status_codes.len == 63);
    assert(status_codes[0].code == 100);
    for (status_codes) |entry| {
        if (entry.code == code) {
            assert(entry.text.len > 0);
            return entry.text;
        }
    }
    assert(code != 200);
    return null;
}

//
// Reports whether a name is one of the methods in the methods table, with
// case significant, because llhttp rejects a lowercase or unknown method in
// a request line. The parser uses the result to accept or refuse a request
// line, and the module layer uses it for method checks.
//
pub fn is_known_method(name: []const u8) bool {
    assert(methods.len == 35);
    assert(methods[0].len > 0);
    for (methods) |method| {
        if (std.mem.eql(u8, method, name)) {
            assert(name.len > 0);
            return true;
        }
    }
    return false;
}

//
// Reports whether one byte may appear in an HTTP token, reading the
// valid_token_chars table from lib/_http_common.js. Token validation and
// chunk extension validation build on this per byte answer.
//
pub fn is_http_token_char(byte: u8) bool {
    assert(valid_token_chars['A']);
    assert(!valid_token_chars[' ']);
    const result = valid_token_chars[byte];
    if (byte >= 128) {
        assert(!result);
    }
    return result;
}

//
// Reports whether a value is a valid HTTP token, translating
// checkIsHttpToken from lib/_http_common.js: an empty value is not a token
// and every byte must be a token character. Header name validation and
// method validation for outgoing requests use the result.
//
pub fn check_is_http_token(value: []const u8) bool {
    assert(valid_token_chars['-']);
    assert(!valid_token_chars[':']);
    if (value.len == 0) {
        return false;
    }
    for (value) |byte| {
        if (!is_http_token_char(byte)) {
            return false;
        }
    }
    assert(value.len > 0);
    return true;
}

//
// Reports whether a header name is valid, matching http.isValidHeaderName
// for a string input: the name must be a non-empty HTTP token. The module
// layer adds the JavaScript type check around this byte level answer.
//
pub fn is_valid_header_name(name: []const u8) bool {
    assert(!check_is_http_token(""));
    assert(check_is_http_token("host"));
    return check_is_http_token(name);
}

//
// Reports whether a header value contains a byte Node.js refuses,
// translating checkInvalidHeaderChar from lib/_http_common.js. Strict mode
// refuses control bytes other than tab and refuses DEL, while allowing tab,
// visible ASCII and bytes from 128 up. Lenient mode, the Fetch header value
// rule Node.js uses for relaxed validation, refuses only NUL, line feed and
// carriage return. The answer is true when an invalid byte is present, as
// in the Node.js function. JavaScript code points above 255 are invalid in
// both modes and are the module layer's check, because this function reads
// the latin1 bytes a value encodes to.
//
pub fn check_invalid_header_char(value: []const u8, lenient: bool) bool {
    assert(!is_http_token_char(0));
    assert(is_http_token_char('~'));
    for (value) |byte| {
        if (lenient) {
            if (byte == 0 or byte == '\n' or byte == '\r') {
                return true;
            }
        } else {
            if (byte == '\t') {
                continue;
            }
            if (byte < 0x20 or byte == 0x7f) {
                return true;
            }
        }
    }
    assert(value.len >= 0);
    return false;
}

//
// Reports whether a header value is valid under strict validation, matching
// http.isValidHeaderValue with no options for a string input. The empty
// value is valid, as it is in Node.js.
//
pub fn is_valid_header_value(value: []const u8) bool {
    assert(!check_invalid_header_char("", false));
    assert(check_invalid_header_char("\r", false));
    return !check_invalid_header_char(value, false);
}

//
// Reports whether a header value is valid under the lenient rule Node.js
// applies with httpValidation set to relaxed, matching
// http.isValidHeaderValue with that option for a string input.
//
pub fn is_valid_header_value_lenient(value: []const u8) bool {
    assert(!check_invalid_header_char("\x01", true));
    assert(check_invalid_header_char("\x00", true));
    return !check_invalid_header_char(value, true);
}

//
// Lowercases one ASCII letter byte and returns every other byte unchanged,
// so header name comparisons fold case the way Node.js folds it without
// touching bytes from 128 up.
//
pub fn ascii_lower_byte(byte: u8) u8 {
    assert('A' + 32 == 'a');
    assert('Z' + 32 == 'z');
    if (byte >= 'A' and byte <= 'Z') {
        const result = byte + 32;
        assert(result >= 'a');
        assert(result <= 'z');
        return result;
    }
    assert(byte < 'A' or byte > 'Z');
    return byte;
}

//
// Reports whether two byte strings match with ASCII letter case folded, the
// comparison header names and header tokens need throughout this file. The
// lengths must match first, so a prefix never counts as a match.
//
pub fn ascii_equal_ignore_case(left: []const u8, right: []const u8) bool {
    assert(ascii_lower_byte('A') == 'a');
    assert(ascii_lower_byte('0') == '0');
    if (left.len != right.len) {
        return false;
    }
    for (left, right) |left_byte, right_byte| {
        if (ascii_lower_byte(left_byte) != ascii_lower_byte(right_byte)) {
            return false;
        }
    }
    assert(left.len == right.len);
    return true;
}

//
// Returns the value of one hexadecimal digit byte, or null for a byte that
// is not a hexadecimal digit. Chunk size parsing uses the result for each
// digit, accepting upper and lower case letters as llhttp does.
//
pub fn hex_digit_value(byte: u8) ?u8 {
    assert('9' - '0' == 9);
    assert('f' - 'a' == 5);
    if (byte >= '0' and byte <= '9') {
        const value = byte - '0';
        assert(value <= 9);
        return value;
    }
    if (byte >= 'a' and byte <= 'f') {
        const value = byte - 'a' + 10;
        assert(value >= 10);
        assert(value <= 15);
        return value;
    }
    if (byte >= 'A' and byte <= 'F') {
        const value = byte - 'A' + 10;
        assert(value >= 10);
        assert(value <= 15);
        return value;
    }
    assert(byte != '0');
    return null;
}

//
// Holds one header field a caller lends to a serializer or a lookup helper:
// a name and a value borrowed from the caller, freed by the caller. Parser
// events carry HeaderPair instead, because those strings are owned copies
// that outlive the parser buffer.
//
pub const HeaderField = struct {
    //
    // The header name as written, with its letter case preserved.
    //
    name: []const u8,

    //
    // The header value with surrounding spaces and tabs already removed by
    // whoever produced the field.
    //
    value: []const u8,
};

//
// Holds one header field a parser event owns: a name and a value allocated
// for the event and freed by event_deinit or header_pairs_deinit. The name
// keeps the letter case the sender used, as Node.js rawHeaders does.
//
pub const HeaderPair = struct {
    //
    // The owned header name as received, with its letter case preserved.
    //
    name: []u8,

    //
    // The owned header value with surrounding spaces and tabs removed, as
    // llhttp delivers header values.
    //
    value: []u8,
};

//
// Frees every name and value in a list of owned header pairs and then the
// list itself, so a caller that took trailers out of an event releases them
// with one call. An empty list allocated by a caller is freed the same way.
//
pub fn header_pairs_deinit(gpa: Allocator, pairs: []HeaderPair) void {
    assert(pairs.len >= 0);
    assert(@sizeOf(HeaderPair) > 0);
    for (pairs) |pair| {
        gpa.free(pair.name);
        gpa.free(pair.value);
    }
    gpa.free(pairs);
}

//
// Names how repeated instances of one header field combine in the headers
// object IncomingMessage builds, following the merge kinds in
// lib/_http_incoming.js. The module layer uses the kind to build that
// object, and join_header_values applies the same rules to a value list.
//
pub const MergeKind = enum {
    //
    // The first value wins and later values are dropped, unless duplicate
    // joining is switched on, in which case values join with a comma.
    //
    first_wins,

    //
    // Values join with a comma and a space into one string.
    //
    join_comma,

    //
    // Values join with a semicolon and a space into one string, which only
    // the cookie field uses.
    //
    join_semicolon,

    //
    // Values collect into an array, which only the set-cookie field uses.
    //
    array,
};

//
// Holds one known header field from lib/_http_incoming.js: its lowercase
// name, which is the key the headers object uses, and how repeated values
// of the field merge.
//
pub const KnownField = struct {
    //
    // The lowercase field name, used as the headers object key.
    //
    name: []const u8,

    //
    // How repeated values of the field merge.
    //
    merge: MergeKind,
};

//
// Lists the 37 known header fields from lib/_http_incoming.js with their
// merge kinds: 18 fields where the first value wins, 17 fields whose values
// join with a comma, the cookie field joining with a semicolon and the
// set-cookie field collecting into an array. A field absent from the list
// joins with a comma, as Node.js treats fields it does not know.
//
pub const known_fields = [_]KnownField{
    .{
        .name = "age",
        .merge = .first_wins,
    },
    .{
        .name = "host",
        .merge = .first_wins,
    },
    .{
        .name = "from",
        .merge = .first_wins,
    },
    .{
        .name = "etag",
        .merge = .first_wins,
    },
    .{
        .name = "server",
        .merge = .first_wins,
    },
    .{
        .name = "referer",
        .merge = .first_wins,
    },
    .{
        .name = "expires",
        .merge = .first_wins,
    },
    .{
        .name = "location",
        .merge = .first_wins,
    },
    .{
        .name = "user-agent",
        .merge = .first_wins,
    },
    .{
        .name = "retry-after",
        .merge = .first_wins,
    },
    .{
        .name = "content-type",
        .merge = .first_wins,
    },
    .{
        .name = "max-forwards",
        .merge = .first_wins,
    },
    .{
        .name = "authorization",
        .merge = .first_wins,
    },
    .{
        .name = "last-modified",
        .merge = .first_wins,
    },
    .{
        .name = "content-length",
        .merge = .first_wins,
    },
    .{
        .name = "if-modified-since",
        .merge = .first_wins,
    },
    .{
        .name = "proxy-authorization",
        .merge = .first_wins,
    },
    .{
        .name = "if-unmodified-since",
        .merge = .first_wins,
    },
    .{
        .name = "date",
        .merge = .join_comma,
    },
    .{
        .name = "vary",
        .merge = .join_comma,
    },
    .{
        .name = "origin",
        .merge = .join_comma,
    },
    .{
        .name = "expect",
        .merge = .join_comma,
    },
    .{
        .name = "accept",
        .merge = .join_comma,
    },
    .{
        .name = "upgrade",
        .merge = .join_comma,
    },
    .{
        .name = "if-match",
        .merge = .join_comma,
    },
    .{
        .name = "connection",
        .merge = .join_comma,
    },
    .{
        .name = "cache-control",
        .merge = .join_comma,
    },
    .{
        .name = "if-none-match",
        .merge = .join_comma,
    },
    .{
        .name = "accept-encoding",
        .merge = .join_comma,
    },
    .{
        .name = "accept-language",
        .merge = .join_comma,
    },
    .{
        .name = "x-forwarded-for",
        .merge = .join_comma,
    },
    .{
        .name = "content-encoding",
        .merge = .join_comma,
    },
    .{
        .name = "x-forwarded-host",
        .merge = .join_comma,
    },
    .{
        .name = "transfer-encoding",
        .merge = .join_comma,
    },
    .{
        .name = "x-forwarded-proto",
        .merge = .join_comma,
    },
    .{
        .name = "cookie",
        .merge = .join_semicolon,
    },
    .{
        .name = "set-cookie",
        .merge = .array,
    },
};

//
// Returns the known field descriptor for a header name with letter case
// folded, or null when Node.js does not know the field. The descriptor
// carries the lowercase name the headers object uses as its key, which is
// what matchKnownFields in lib/_http_incoming.js returns for a known field.
//
pub fn known_field(name: []const u8) ?KnownField {
    assert(known_fields.len == 37);
    assert(known_fields[0].name.len > 0);
    for (known_fields) |field| {
        if (ascii_equal_ignore_case(field.name, name)) {
            assert(field.name.len == name.len);
            return field;
        }
    }
    return null;
}

//
// Returns how repeated values of a header field merge in the headers
// object: the known field kind for a known field, and join_comma for a
// field Node.js does not know, matching _addHeaderLine in
// lib/_http_incoming.js.
//
pub fn header_merge_kind(name: []const u8) MergeKind {
    assert(known_fields.len == 37);
    assert(name.len >= 0);
    if (known_field(name)) |field| {
        assert(field.name.len == name.len);
        return field.merge;
    }
    return .join_comma;
}

//
// Returns the separator repeated values join with for a merge kind, or null
// for the kinds that produce no joined string: first_wins drops later
// values and array collects them. The module layer uses the separator when
// it builds the headers object incrementally.
//
pub fn merge_separator(kind: MergeKind) ?[]const u8 {
    assert(@intFromEnum(MergeKind.first_wins) == 0);
    assert(@intFromEnum(MergeKind.array) == 3);
    switch (kind) {
        .join_comma => {
            return ", ";
        },
        .join_semicolon => {
            return "; ";
        },
        .first_wins, .array => {
            return null;
        },
    }
}

//
// Joins the values of one header field into the single string the headers
// object holds, applying the merge kind of the field: comma and semicolon
// kinds join every value, first_wins keeps the first value unless
// join_duplicate_headers is set, in which case it joins with a comma as
// Node.js does with that option, and array returns null because set-cookie
// values stay an array. An empty value list returns null. The returned
// string is owned by the caller and freed with the same allocator.
//
pub fn join_header_values(
    gpa: Allocator,
    name: []const u8,
    values: []const []const u8,
    join_duplicate_headers: bool,
) Allocator.Error!?[]u8 {
    assert(name.len > 0);
    assert(known_fields.len == 37);
    if (values.len == 0) {
        return null;
    }
    const kind = header_merge_kind(name);
    if (kind == .array) {
        return null;
    }
    if (kind == .first_wins and !join_duplicate_headers) {
        const copy = try gpa.dupe(u8, values[0]);
        assert(copy.len == values[0].len);
        return copy;
    }
    var separator: []const u8 = ", ";
    if (merge_separator(kind)) |found| {
        separator = found;
    }
    assert(separator.len == 2);
    var total: u64 = 0;
    for (values) |value| {
        total += value.len;
    }
    total += separator.len * (values.len - 1);
    const joined = try gpa.alloc(u8, @intCast(total));
    errdefer gpa.free(joined);
    var offset: u64 = 0;
    for (values, 0..) |value, index| {
        if (index > 0) {
            @memcpy(joined[@intCast(offset)..][0..separator.len], separator);
            offset += separator.len;
        }
        @memcpy(joined[@intCast(offset)..][0..value.len], value);
        offset += value.len;
    }
    assert(offset == total);
    assert(joined.len == total);
    return joined;
}

//
// Returns the value of the first header field with a given name, folding
// letter case, or null when no field carries the name. The module layer
// uses the result for single value lookups such as host and content type.
//
pub fn find_header_value(fields: []const HeaderField, name: []const u8) ?[]const u8 {
    assert(name.len > 0);
    assert(fields.len >= 0);
    for (fields) |field| {
        if (ascii_equal_ignore_case(field.name, name)) {
            assert(field.name.len == name.len);
            return field.value;
        }
    }
    return null;
}

//
// Reports whether a comma separated header value list contains a token,
// folding letter case and trimming spaces and tabs around each item. The
// connection, transfer-encoding and upgrade checks read token lists this
// way, so "keep-alive, Upgrade" contains both of its tokens.
//
pub fn header_value_has_token(value: []const u8, token: []const u8) bool {
    assert(token.len > 0);
    assert(value.len >= 0);
    var start: u64 = 0;
    while (start <= value.len) {
        var end = start;
        while (end < value.len and value[@intCast(end)] != ',') {
            end += 1;
        }
        var item_start = start;
        var item_end = end;
        while (item_start < item_end and is_space_or_tab(value[@intCast(item_start)])) {
            item_start += 1;
        }
        while (item_end > item_start and is_space_or_tab(value[@intCast(item_end - 1)])) {
            item_end -= 1;
        }
        const item = value[@intCast(item_start)..@intCast(item_end)];
        if (ascii_equal_ignore_case(item, token)) {
            assert(item.len == token.len);
            return true;
        }
        if (end >= value.len) {
            break;
        }
        start = end + 1;
    }
    return false;
}

//
// Reports whether any field with a given name carries a token in its comma
// separated value, folding letter case for both the name and the token.
// Repeated connection fields therefore count together, as they do in
// llhttp's keep-alive and upgrade decisions.
//
pub fn header_fields_have_token(
    fields: []const HeaderField,
    name: []const u8,
    token: []const u8,
) bool {
    assert(name.len > 0);
    assert(token.len > 0);
    for (fields) |field| {
        if (ascii_equal_ignore_case(field.name, name)) {
            if (header_value_has_token(field.value, token)) {
                return true;
            }
        }
    }
    return false;
}

//
// Reports whether a byte is a space or a tab, the two bytes HTTP allows
// around header values and list items. Trimming code throughout this file
// reads the answer instead of restating the pair.
//
pub fn is_space_or_tab(byte: u8) bool {
    assert(' ' == 0x20);
    assert('\t' == 0x09);
    const result = byte == ' ' or byte == '\t';
    if (result) {
        assert(byte <= 0x20);
    }
    return result;
}

//
// Trims spaces and tabs from both ends of a byte string and returns the
// remaining middle, which is how llhttp delivers a header value. Interior
// spaces and tabs stay, so "a b" keeps its middle space.
//
pub fn trim_space_tab(value: []const u8) []const u8 {
    assert(is_space_or_tab(' '));
    assert(is_space_or_tab('\t'));
    var start: u64 = 0;
    var end: u64 = value.len;
    while (start < end and is_space_or_tab(value[@intCast(start)])) {
        start += 1;
    }
    while (end > start and is_space_or_tab(value[@intCast(end - 1)])) {
        end -= 1;
    }
    assert(start <= end);
    assert(end <= value.len);
    return value[@intCast(start)..@intCast(end)];
}

//
// Reports whether a status code is informational, from 100 to 199. A
// response with an informational status carries no body and a final
// response follows it, except 101, which switches protocols and hands the
// connection to the upgraded protocol.
//
pub fn is_informational_status(code: u16) bool {
    assert(code >= 0);
    assert(code <= 999 or code > 999);
    const result = code >= 100 and code <= 199;
    if (result) {
        assert(code < 200);
    }
    return result;
}

//
// Reports whether a response status carries no body regardless of its
// headers: every informational status, 204 and 304. The parser uses the
// answer for body framing, and a content-length header on such a response
// describes the body a matching request would have carried, so it does not
// frame bytes on the connection.
//
pub fn status_has_no_body(code: u16) bool {
    assert(is_informational_status(100));
    assert(!is_informational_status(200));
    if (is_informational_status(code)) {
        return true;
    }
    const result = code == 204 or code == 304;
    if (result) {
        assert(code >= 200);
    }
    return result;
}

//
// Reports whether a response to a request with the given method carries no
// body: a response to HEAD never carries one, and neither does a response
// whose status has no body. The parser applies the same rule through the
// method a caller records with Parser.expect_response.
//
pub fn response_has_no_body(code: u16, request_method: []const u8) bool {
    assert(request_method.len > 0);
    assert(status_has_no_body(204));
    if (std.mem.eql(u8, request_method, "HEAD")) {
        return true;
    }
    const result = status_has_no_body(code);
    if (!result) {
        assert(code != 304);
    }
    return result;
}

//
// Reports whether header fields carry an Expect field asking for
// 100-continue, using the continueExpression rule from lib/_http_common.js:
// the text 100-continue appears with a non-word byte or the value edge on
// each side, folding letter case. A server uses the answer to decide
// whether to send the interim response before reading the body.
//
pub fn expects_continue(fields: []const HeaderField) bool {
    assert(fields.len >= 0);
    assert("100-continue".len == 12);
    for (fields) |field| {
        if (ascii_equal_ignore_case(field.name, "expect")) {
            if (value_has_word(field.value, "100-continue")) {
                return true;
            }
        }
    }
    return false;
}

//
// Reports whether a value contains a word with a non-word byte or the value
// edge on each side, folding letter case, which is the form of the
// chunkExpression and continueExpression patterns in lib/_http_common.js
// without a regular expression engine. A word byte is a letter, a digit or
// an underscore.
//
pub fn value_has_word(value: []const u8, word: []const u8) bool {
    assert(word.len > 0);
    assert(value.len >= 0);
    if (value.len < word.len) {
        return false;
    }
    var start: u64 = 0;
    while (start + word.len <= value.len) {
        const slice = value[@intCast(start)..@intCast(start + word.len)];
        if (ascii_equal_ignore_case(slice, word)) {
            var before_ok = true;
            if (start > 0) {
                before_ok = !is_word_byte(value[@intCast(start - 1)]);
            }
            var after_ok = true;
            if (start + word.len < value.len) {
                after_ok = !is_word_byte(value[@intCast(start + word.len)]);
            }
            if (before_ok and after_ok) {
                return true;
            }
        }
        start += 1;
    }
    assert(start > 0);
    return false;
}

//
// Reports whether a byte is a word byte for value_has_word: a letter, a
// digit or an underscore, matching the regular expression word class the
// Node.js patterns use.
//
pub fn is_word_byte(byte: u8) bool {
    assert(is_http_token_char('_'));
    assert(is_http_token_char('a'));
    var result = false;
    if (byte >= 'a' and byte <= 'z') {
        result = true;
    }
    if (byte >= 'A' and byte <= 'Z') {
        result = true;
    }
    if (byte >= '0' and byte <= '9') {
        result = true;
    }
    if (byte == '_') {
        result = true;
    }
    if (result) {
        assert(byte != '-');
    }
    return result;
}

//
// Reports whether header fields ask to upgrade the connection: a connection
// field carrying the upgrade token together with an upgrade field naming
// the protocol. llhttp reports an upgrade only when both are present, and
// the parser applies the same rule.
//
pub fn is_upgrade_request(fields: []const HeaderField) bool {
    assert(fields.len >= 0);
    assert("upgrade".len == 7);
    if (!header_fields_have_token(fields, "connection", "upgrade")) {
        return false;
    }
    const result = find_header_value(fields, "upgrade") != null;
    if (result) {
        assert(header_fields_have_token(fields, "connection", "upgrade"));
    }
    return result;
}

//
// Works out whether a connection stays open after a message with the given
// version and header fields, following llhttp: HTTP/1.1 and later stays
// open unless a connection field carries the close token, HTTP/1.0 closes
// unless a connection field carries the keep-alive token, and HTTP/0.9
// closes. Body framing can still force a close, which the parser applies
// on top of this answer for a body that ends at connection close.
//
pub fn determine_keep_alive(
    version_major: u8,
    version_minor: u8,
    fields: []const HeaderField,
) bool {
    assert(version_major <= 9);
    assert(version_minor <= 9);
    if (version_major == 0) {
        return false;
    }
    if (header_fields_have_token(fields, "connection", "close")) {
        return false;
    }
    if (version_major > 1 or version_minor >= 1) {
        return true;
    }
    const result = header_fields_have_token(fields, "connection", "keep-alive");
    if (result) {
        assert(version_major == 1);
        assert(version_minor == 0);
    }
    return result;
}

//
// Names the failures the serializer helpers report. The module layer maps
// each one onto the Node.js error for the same input, such as
// ERR_INVALID_CHAR for a header name or value Node.js refuses, so the cases
// stay apart here instead of collapsing into one invalid input failure.
//
pub const SerializeError = error{
    //
    // A request method that is not a valid HTTP token.
    //
    InvalidMethod,

    //
    // A request target that is empty or carries a space, a control byte,
    // DEL or a byte from 128 up.
    //
    InvalidUrl,

    //
    // An HTTP version other than 1.0 or 1.1 for an outgoing start line.
    //
    InvalidVersion,

    //
    // A status code outside the range from 100 to 999.
    //
    InvalidStatusCode,

    //
    // A status message carrying a byte strict header value validation
    // refuses.
    //
    InvalidStatusMessage,

    //
    // A header name that is not a valid HTTP token.
    //
    InvalidHeaderName,

    //
    // A header value carrying a byte strict header value validation
    // refuses.
    //
    InvalidHeaderValue,

    //
    // A chunk extension that does not follow the extension grammar the
    // parser accepts.
    //
    InvalidChunkExtension,

    //
    // The passed allocator could not satisfy an allocation.
    //
    OutOfMemory,
};

//
// Reports whether a chunk extension list is one the parser accepts: one or
// more extensions separated by semicolons with no spaces, each a token with
// an optional equals sign and a token or quoted string value. llhttp in
// strict mode refuses a space inside the extension list and refuses an
// empty extension, and the serializer applies the same grammar so a chunk
// it writes parses back.
//
pub fn is_valid_chunk_extension(extension: []const u8) bool {
    assert(is_http_token_char('=') == false);
    assert(is_http_token_char(';') == false);
    if (extension.len == 0) {
        return false;
    }
    var index: u64 = 0;
    while (index < extension.len) {
        const name_start = index;
        while (index < extension.len and is_http_token_char(extension[@intCast(index)])) {
            index += 1;
        }
        if (index == name_start) {
            return false;
        }
        if (index < extension.len and extension[@intCast(index)] == '=') {
            index += 1;
            if (index >= extension.len) {
                return false;
            }
            if (extension[@intCast(index)] == '"') {
                index += 1;
                var closed = false;
                while (index < extension.len) {
                    const byte = extension[@intCast(index)];
                    index += 1;
                    if (byte == '"') {
                        closed = true;
                        break;
                    }
                    if (byte == '\\') {
                        if (index >= extension.len) {
                            return false;
                        }
                        index += 1;
                    } else {
                        if (byte < 0x20 and byte != '\t') {
                            return false;
                        }
                        if (byte == 0x7f) {
                            return false;
                        }
                    }
                }
                if (!closed) {
                    return false;
                }
            } else {
                const value_start = index;
                while (index < extension.len) {
                    if (!is_http_token_char(extension[@intCast(index)])) {
                        break;
                    }
                    index += 1;
                }
                if (index == value_start) {
                    return false;
                }
            }
        }
        if (index >= extension.len) {
            break;
        }
        if (extension[@intCast(index)] != ';') {
            return false;
        }
        index += 1;
        if (index >= extension.len) {
            return false;
        }
    }
    assert(index == extension.len);
    return true;
}

//
// Appends bytes to an output list, converting the allocator failure into
// the serializer error set, so each render helper grows its output through
// one checked path.
//
pub fn __append_bytes(
    gpa: Allocator,
    output: *std.ArrayList(u8),
    bytes: []const u8,
) SerializeError!void {
    assert(bytes.len >= 0);
    assert(output.items.len >= 0);
    output.appendSlice(gpa, bytes) catch {
        return error.OutOfMemory;
    };
    assert(output.items.len >= bytes.len);
}

//
// Appends a version of the form HTTP/1.1 to an output list after checking
// the version is one an outgoing start line may carry, 1.0 or 1.1, because
// Node.js writes no other version for a request or a response.
//
pub fn __append_version(
    gpa: Allocator,
    output: *std.ArrayList(u8),
    version_major: u8,
    version_minor: u8,
) SerializeError!void {
    assert(version_major <= 9);
    assert(version_minor <= 9);
    if (version_major != 1) {
        return error.InvalidVersion;
    }
    if (version_minor > 1) {
        return error.InvalidVersion;
    }
    try __append_bytes(gpa, output, "HTTP/1.");
    const digit = [1]u8{'0' + version_minor};
    try __append_bytes(gpa, output, &digit);
    assert(output.items.len >= 8);
}

//
// Renders a response status line with its line ending, of the form
// HTTP/1.1 200 OK followed by CRLF. A null message uses the reason phrase
// from status_codes, or an empty message for a code the table does not
// carry, and the space before the message is written even when the message
// is empty, as Node.js writes it. The returned bytes are owned by the
// caller and freed with the same allocator.
//
pub fn render_status_line(
    gpa: Allocator,
    version_major: u8,
    version_minor: u8,
    status_code: u16,
    status_message: ?[]const u8,
) SerializeError![]u8 {
    assert(status_codes.len == 63);
    assert(version_major <= 9);
    if (status_code < 100 or status_code > 999) {
        return error.InvalidStatusCode;
    }
    var message: []const u8 = "";
    if (status_message) |given| {
        message = given;
    } else {
        if (status_text(status_code)) |text| {
            message = text;
        }
    }
    if (check_invalid_header_char(message, false)) {
        return error.InvalidStatusMessage;
    }
    var output: std.ArrayList(u8) = .empty;
    errdefer output.deinit(gpa);
    try __append_version(gpa, &output, version_major, version_minor);
    try __append_bytes(gpa, &output, " ");
    var code_buffer: [3]u8 = undefined;
    const code_text = std.fmt.bufPrint(&code_buffer, "{d}", .{status_code}) catch {
        return error.InvalidStatusCode;
    };
    assert(code_text.len == 3);
    try __append_bytes(gpa, &output, code_text);
    try __append_bytes(gpa, &output, " ");
    try __append_bytes(gpa, &output, message);
    try __append_bytes(gpa, &output, "\r\n");
    const rendered = output.toOwnedSlice(gpa) catch {
        return error.OutOfMemory;
    };
    assert(rendered.len >= 15);
    return rendered;
}

//
// Renders a request line with its line ending, of the form
// GET /path HTTP/1.1 followed by CRLF. The method must be a valid HTTP
// token, which allows a method outside the methods table as Node.js allows
// for an outgoing request, and the target must be non-empty visible ASCII
// with no space. The returned bytes are owned by the caller and freed with
// the same allocator.
//
pub fn render_request_line(
    gpa: Allocator,
    method: []const u8,
    url: []const u8,
    version_major: u8,
    version_minor: u8,
) SerializeError![]u8 {
    assert(version_major <= 9);
    assert(version_minor <= 9);
    if (!check_is_http_token(method)) {
        return error.InvalidMethod;
    }
    if (url.len == 0) {
        return error.InvalidUrl;
    }
    for (url) |byte| {
        if (byte <= 0x20 or byte >= 0x7f) {
            return error.InvalidUrl;
        }
    }
    var output: std.ArrayList(u8) = .empty;
    errdefer output.deinit(gpa);
    try __append_bytes(gpa, &output, method);
    try __append_bytes(gpa, &output, " ");
    try __append_bytes(gpa, &output, url);
    try __append_bytes(gpa, &output, " ");
    try __append_version(gpa, &output, version_major, version_minor);
    try __append_bytes(gpa, &output, "\r\n");
    const rendered = output.toOwnedSlice(gpa) catch {
        return error.OutOfMemory;
    };
    assert(rendered.len > method.len + url.len);
    return rendered;
}

//
// Renders one header line with its line ending, of the form
// Name: value followed by CRLF, after checking the name is a valid token
// and the value passes strict header value validation. The space after the
// colon is written even for an empty value, as Node.js writes it. The
// returned bytes are owned by the caller and freed with the same
// allocator.
//
pub fn render_header_line(gpa: Allocator, field: HeaderField) SerializeError![]u8 {
    assert(field.name.len >= 0);
    assert(field.value.len >= 0);
    if (!is_valid_header_name(field.name)) {
        return error.InvalidHeaderName;
    }
    if (!is_valid_header_value(field.value)) {
        return error.InvalidHeaderValue;
    }
    var output: std.ArrayList(u8) = .empty;
    errdefer output.deinit(gpa);
    try __append_header_line(gpa, &output, field);
    const rendered = output.toOwnedSlice(gpa) catch {
        return error.OutOfMemory;
    };
    assert(rendered.len >= field.name.len + 4);
    return rendered;
}

//
// Appends one checked header line to an output list, so the header block
// and trailer renderers share the validation and the line form with
// render_header_line.
//
pub fn __append_header_line(
    gpa: Allocator,
    output: *std.ArrayList(u8),
    field: HeaderField,
) SerializeError!void {
    assert(field.name.len >= 0);
    assert(output.items.len >= 0);
    if (!is_valid_header_name(field.name)) {
        return error.InvalidHeaderName;
    }
    if (!is_valid_header_value(field.value)) {
        return error.InvalidHeaderValue;
    }
    try __append_bytes(gpa, output, field.name);
    try __append_bytes(gpa, output, ": ");
    try __append_bytes(gpa, output, field.value);
    try __append_bytes(gpa, output, "\r\n");
    assert(output.items.len >= field.name.len + 4);
}

//
// Renders a whole header block: one line per field in the order given and
// the empty line that ends the head. An empty field list renders just the
// empty line. Every field is validated as render_header_line validates it,
// and no output is returned when a field is refused. The returned bytes
// are owned by the caller and freed with the same allocator.
//
pub fn render_header_block(
    gpa: Allocator,
    fields: []const HeaderField,
) SerializeError![]u8 {
    assert(fields.len >= 0);
    assert(max_header_size_default == 16384);
    var output: std.ArrayList(u8) = .empty;
    errdefer output.deinit(gpa);
    for (fields) |field| {
        try __append_header_line(gpa, &output, field);
    }
    try __append_bytes(gpa, &output, "\r\n");
    const rendered = output.toOwnedSlice(gpa) catch {
        return error.OutOfMemory;
    };
    assert(rendered.len >= 2);
    return rendered;
}

//
// Renders trailer fields after the final chunk size line: one line per
// field and the empty line that ends the message. An empty field list
// renders just the empty line, which completes a chunked message with no
// trailers when it follows the zero chunk size. The returned bytes are
// owned by the caller and freed with the same allocator.
//
pub fn render_trailers(
    gpa: Allocator,
    fields: []const HeaderField,
) SerializeError![]u8 {
    assert(fields.len >= 0);
    assert(max_header_pairs_default == 1000);
    var output: std.ArrayList(u8) = .empty;
    errdefer output.deinit(gpa);
    for (fields) |field| {
        try __append_header_line(gpa, &output, field);
    }
    try __append_bytes(gpa, &output, "\r\n");
    const rendered = output.toOwnedSlice(gpa) catch {
        return error.OutOfMemory;
    };
    assert(rendered.len >= 2);
    return rendered;
}

//
// Renders the final chunk of a chunked body together with its trailers:
// the zero chunk size line, one line per trailer field and the empty line
// that ends the message. The returned bytes are owned by the caller and
// freed with the same allocator.
//
pub fn render_final_chunk(
    gpa: Allocator,
    trailers: []const HeaderField,
) SerializeError![]u8 {
    assert(trailers.len >= 0);
    assert("0\r\n".len == 3);
    var output: std.ArrayList(u8) = .empty;
    errdefer output.deinit(gpa);
    try __append_bytes(gpa, &output, "0\r\n");
    for (trailers) |field| {
        try __append_header_line(gpa, &output, field);
    }
    try __append_bytes(gpa, &output, "\r\n");
    const rendered = output.toOwnedSlice(gpa) catch {
        return error.OutOfMemory;
    };
    assert(rendered.len >= 5);
    return rendered;
}

//
// Renders one chunk of a chunked body: the data length in lowercase
// hexadecimal, an optional extension list after a semicolon, CRLF, the
// data and a closing CRLF. An empty data slice renders the zero chunk and
// its closing empty line, ending the body, so a caller with trailers uses
// render_final_chunk for the last chunk instead. The extension, when
// given, must follow the grammar is_valid_chunk_extension checks. The
// returned bytes are owned by the caller and freed with the same
// allocator.
//
pub fn render_chunk(
    gpa: Allocator,
    data: []const u8,
    extension: ?[]const u8,
) SerializeError![]u8 {
    assert(data.len >= 0);
    assert(hex_digit_value('f') == 15);
    if (extension) |given| {
        if (!is_valid_chunk_extension(given)) {
            return error.InvalidChunkExtension;
        }
    }
    var output: std.ArrayList(u8) = .empty;
    errdefer output.deinit(gpa);
    var size_buffer: [16]u8 = undefined;
    const size_text = std.fmt.bufPrint(&size_buffer, "{x}", .{data.len}) catch {
        return error.OutOfMemory;
    };
    assert(size_text.len >= 1);
    try __append_bytes(gpa, &output, size_text);
    if (extension) |given| {
        try __append_bytes(gpa, &output, ";");
        try __append_bytes(gpa, &output, given);
    }
    try __append_bytes(gpa, &output, "\r\n");
    try __append_bytes(gpa, &output, data);
    try __append_bytes(gpa, &output, "\r\n");
    if (data.len == 0 and extension == null) {
        assert(output.items.len == 5);
    }
    const rendered = output.toOwnedSlice(gpa) catch {
        return error.OutOfMemory;
    };
    assert(rendered.len >= data.len + 5);
    return rendered;
}

//
// Names which side of a connection a parser reads: requests arriving at a
// server, or responses arriving at a client. The start line grammar and
// the body framing rules differ between the two, so the parser carries the
// kind from its options through every message it reads.
//
pub const ParserKind = enum {
    //
    // The parser reads request lines, as a server does.
    //
    request,

    //
    // The parser reads status lines, as a client does.
    //
    response,
};

//
// Names how the body of one message is framed on the connection, as the
// parser worked it out from the head. The module layer reads the framing
// from the head event to know whether a body follows and whether the
// connection can carry another message afterwards.
//
pub const BodyFraming = enum {
    //
    // The message has no body: a request with no length information, a
    // response to HEAD, an informational response, 204 or 304.
    //
    none,

    //
    // The body is the byte count a content-length field declares.
    //
    content_length,

    //
    // The body is chunked transfer coding, ending with trailers.
    //
    chunked,

    //
    // The body runs until the connection closes, which is a response with
    // no length information.
    //
    until_close,

    //
    // The connection switches to another protocol after the head, for an
    // upgrade or a CONNECT tunnel, and the bytes after the head belong to
    // that protocol.
    //
    tunnel,
};

//
// Holds the settings a parser is created with. The defaults match Node.js:
// a head limit of max_header_size_default bytes, a collected pair limit of
// max_header_pairs_default and strict parsing. A caller overrides a field
// for the matching Node.js option, such as maxHeaderSize on a server.
//
pub const ParserOptions = struct {
    //
    // Which side of the connection the parser reads.
    //
    kind: ParserKind,

    //
    // The largest head, start line and header lines together, the parser
    // accepts before it reports header overflow. Zero selects the default,
    // as Node.js treats a zero maxHeaderSize.
    //
    max_header_size: u32 = max_header_size_default,

    //
    // The largest count of header pairs the parser collects into a head or
    // trailers event. Later pairs are dropped from the collected list and
    // still count for body framing, as Node.js drops them. Zero collects
    // without a limit.
    //
    max_header_pairs: u32 = max_header_pairs_default,

    //
    // Whether lenient parsing is on, the core form of the Node.js
    // insecureHTTPParser option. Lenient mode accepts a bare line feed as a
    // line ending, spaces before a header colon, a folded header value
    // continuation line and control bytes other than NUL, carriage return
    // and line feed in a header value. It covers part of llhttp's lenient
    // flags, not all of them, so an input llhttp accepts only under a
    // lenient flag outside that list still fails here.
    //
    lenient: bool = false,
};

//
// Holds one parse failure in the form Node.js reports it: the llhttp reason
// text and the llhttp error code. The message a JavaScript program sees is
// the reason behind a Parse Error prefix, which parse_failure_message
// builds. Both strings are constants this file owns, so a failure event
// needs no freeing beyond event_deinit.
//
pub const ParseFailure = struct {
    //
    // The llhttp reason text, such as Expected HTTP/, RTSP/ or ICE/. The
    // reason is empty for the end of file failure, where Node.js reports
    // the message Parse Error with no reason after it.
    //
    reason: []const u8,

    //
    // The llhttp error code, such as HPE_INVALID_CONSTANT, which Node.js
    // carries as the error code of the parse error.
    //
    code: []const u8,
};

//
// Builds the message Node.js gives a parse error from its failure: Parse
// Error, a colon, a space and the reason, or Parse Error alone when the
// reason is empty. The returned bytes are owned by the caller and freed
// with the same allocator.
//
pub fn parse_failure_message(gpa: Allocator, failure: ParseFailure) Allocator.Error![]u8 {
    assert(failure.code.len > 0);
    assert(failure.reason.len >= 0);
    if (failure.reason.len == 0) {
        const message = try gpa.dupe(u8, "Parse Error");
        assert(message.len == 11);
        return message;
    }
    const message = try std.fmt.allocPrint(gpa, "Parse Error: {s}", .{failure.reason});
    assert(message.len == failure.reason.len + 13);
    return message;
}

//
// Holds the head of one message as a parser event delivers it: the start
// line fields, the collected header pairs in received order and the
// decisions the parser made from the head. Every string and the pair list
// are owned by the event and freed by event_deinit, so a caller may keep
// the head while the body arrives.
//
pub const Head = struct {
    //
    // Which side of the connection the message arrived from.
    //
    kind: ParserKind,

    //
    // The request method, owned, for a request head. Null for a response.
    //
    method: ?[]u8,

    //
    // The request target as received, owned, for a request head. Null for
    // a response.
    //
    url: ?[]u8,

    //
    // The response status code for a response head, or zero for a request.
    //
    status_code: u16,

    //
    // The response status message as received, owned, for a response head.
    // The message is an empty string when the status line carried none.
    // Null for a request.
    //
    status_message: ?[]u8,

    //
    // The major version digit from the start line, 0 or 1 or 2.
    //
    version_major: u8,

    //
    // The minor version digit from the start line.
    //
    version_minor: u8,

    //
    // The collected header pairs in received order, owned, with letter
    // case preserved and values trimmed, as Node.js rawHeaders carries
    // them. Pairs past the collected pair limit are absent.
    //
    headers: []HeaderPair,

    //
    // How the body after this head is framed.
    //
    framing: BodyFraming,

    //
    // The declared body length when a content-length field was present,
    // even when the framing does not use it, such as on a response to
    // HEAD. Null when no content-length field arrived.
    //
    content_length: ?u64,

    //
    // Whether the connection stays open for another message after this
    // one, from the version, the connection fields and the framing.
    //
    keep_alive: bool,

    //
    // Whether the connection switches protocol after this head, for an
    // upgrade request, a CONNECT request, a 101 response or a response to
    // CONNECT. Bytes after the head are the new protocol's, kept as parser
    // leftover.
    //
    upgrade: bool,

    //
    // Whether a request head expects 100-continue through its expect
    // field. Always false for a response head.
    //
    expect_continue: bool,
};

//
// Holds one parser event. A caller feeds bytes with Parser.feed and reads
// events with Parser.next_event until it returns the none event, which
// means more bytes are needed or the connection has switched protocol.
// Events arrive in wire order: a head, body chunks, trailers when a chunked
// body carried them, and message_complete. A parse_error event arrives once
// and the parser then reads no further messages until Parser.reset.
//
pub const Event = union(enum) {
    //
    // No event is ready: the parser needs more bytes, or the connection
    // has switched protocol and the leftover bytes belong to it.
    //
    none,

    //
    // A message head is complete and its body framing is decided.
    //
    head: Head,

    //
    // A piece of message body, owned, freed by event_deinit. Pieces follow
    // the feed boundaries and chunk boundaries, so a caller joins them in
    // order.
    //
    body: []u8,

    //
    // The trailer pairs of a chunked body, owned, freed by event_deinit.
    // The event arrives only when the body carried at least one trailer
    // pair the parser collected, before message_complete.
    //
    trailers: []HeaderPair,

    //
    // The message is complete. The next event, when bytes for it are
    // already fed, belongs to the next message on the connection, which is
    // how pipelined requests and interim responses are read.
    //
    message_complete,

    //
    // The input does not follow HTTP as llhttp reads it. The failure
    // carries the llhttp reason and code.
    //
    parse_error: ParseFailure,
};

//
// Frees the owned strings and lists an event carries and returns the event
// to the none case, so freeing twice is safe. A caller frees every event
// next_event returns, including the none and message_complete cases, which
// own no allocation.
//
pub fn event_deinit(gpa: Allocator, event: *Event) void {
    assert(@sizeOf(Event) > 0);
    assert(@sizeOf(Head) > 0);
    switch (event.*) {
        .head => |head| {
            if (head.method) |method| {
                gpa.free(method);
            }
            if (head.url) |url| {
                gpa.free(url);
            }
            if (head.status_message) |message| {
                gpa.free(message);
            }
            header_pairs_deinit(gpa, head.headers);
        },
        .body => |body| {
            gpa.free(body);
        },
        .trailers => |trailers| {
            header_pairs_deinit(gpa, trailers);
        },
        .none, .message_complete, .parse_error => {
        },
    }
    event.* = .none;
    assert(event.* == .none);
}

//
// Names where a parser stands inside the message it is reading. The state
// advances as lines and body pieces are consumed, returns to start_line
// after a complete message so pipelined input parses, and stops at
// upgraded or failed until Parser.reset.
//
pub const ParserState = enum {
    //
    // Waiting for a request line or a status line.
    //
    start_line,

    //
    // Reading header lines after a start line.
    //
    headers,

    //
    // Reading a body of the length a content-length field declared.
    //
    body_content_length,

    //
    // Reading a chunk size line of a chunked body.
    //
    body_chunk_size,

    //
    // Reading the data of one chunk.
    //
    body_chunk_data,

    //
    // Reading the CRLF that follows chunk data.
    //
    body_chunk_data_crlf,

    //
    // Reading trailer lines after the zero chunk.
    //
    trailers,

    //
    // Reading a response body that ends when the connection closes.
    //
    body_until_close,

    //
    // The connection switched protocol and leftover bytes belong to the
    // new protocol.
    //
    upgraded,

    //
    // A parse failure ended reading until the parser is reset.
    //
    failed,
};

//
// Holds an incremental HTTP parser for one connection. A caller creates it
// with Parser.init, feeds socket bytes with Parser.feed in whatever pieces
// they arrive, and reads events with Parser.next_event after each feed.
// Bytes for a later message stay buffered across a message_complete event,
// so pipelining needs no caller bookkeeping. The parser owns its buffer and
// the partly read head; Parser.deinit frees them with the allocator the
// caller passed to the feeding calls. No allocator is stored, so every call
// that may allocate takes one.
//
pub const Parser = struct {
    //
    // Which side of the connection the parser reads, from its options.
    //
    kind: ParserKind,

    //
    // The head byte limit in force, with a zero option already replaced by
    // the default.
    //
    max_header_size: u32,

    //
    // The collected header pair limit in force, where zero collects
    // without a limit.
    //
    max_header_pairs: u32,

    //
    // Whether lenient parsing is on, from its options.
    //
    lenient: bool,

    //
    // Where the parser stands inside the current message.
    //
    state: ParserState = .start_line,

    //
    // Fed bytes not yet consumed, owned by the parser. The consumed prefix
    // before buffer_offset is dead space the next feed compacts away.
    //
    buffer: std.ArrayList(u8) = .empty,

    //
    // The count of consumed bytes at the front of buffer, so leftover
    // bytes are buffer.items from this offset on.
    //
    buffer_offset: u64 = 0,

    //
    // Whether the caller reported the connection closed through
    // Parser.finish. A body that ends at close completes then, and a
    // partly read message fails with the end of file failure.
    //
    finished: bool = false,

    //
    // Whether a message_complete event is ready to return, set when a head
    // with no body or a finished body has been delivered and the complete
    // event has not.
    //
    complete_pending: bool = false,

    //
    // Whether the pending complete event ends an interim informational
    // response, so the recorded request method stays in force for the
    // final response that follows.
    //
    complete_is_interim: bool = false,

    //
    // Whether the parser switches to the upgraded state when the pending
    // complete event is delivered.
    //
    upgrade_after_complete: bool = false,

    //
    // The method of the request a response parser is answering, recorded
    // through Parser.expect_response: whether it was HEAD, so the response
    // carries no body.
    //
    response_to_head: bool = false,

    //
    // Whether the request a response parser is answering was CONNECT, so
    // its response switches the connection to the tunnel.
    //
    response_to_connect: bool = false,

    //
    // The owned method of the partly read request head, moved into the
    // head event when the headers complete.
    //
    pending_method: ?[]u8 = null,

    //
    // The owned target of the partly read request head.
    //
    pending_url: ?[]u8 = null,

    //
    // The status code of the partly read response head, or zero while no
    // status line has been read.
    //
    pending_status_code: u16 = 0,

    //
    // The owned status message of the partly read response head.
    //
    pending_status_message: ?[]u8 = null,

    //
    // The major version digit of the partly read head.
    //
    pending_version_major: u8 = 0,

    //
    // The minor version digit of the partly read head.
    //
    pending_version_minor: u8 = 0,

    //
    // The collected header pairs of the partly read head, owned, moved
    // into the head event when the headers complete.
    //
    pending_headers: std.ArrayList(HeaderPair) = .empty,

    //
    // The collected trailer pairs of the chunked body being read, owned,
    // moved into the trailers event when the trailer block completes.
    //
    pending_trailers: std.ArrayList(HeaderPair) = .empty,

    //
    // The head bytes consumed for the current head or trailer block, start
    // line and line endings included, checked against max_header_size.
    //
    head_bytes: u64 = 0,

    //
    // Whether a content-length field arrived in the current head, counted
    // even when the pair itself was dropped past the collected pair limit,
    // because framing reads it either way.
    //
    content_length_seen: bool = false,

    //
    // The declared body length from the content-length field, valid when
    // content_length_seen is set.
    //
    content_length_value: u64 = 0,

    //
    // Whether a transfer-encoding field arrived in the current head.
    //
    transfer_encoding_seen: bool = false,

    //
    // Whether a transfer-encoding token list carried the chunked token.
    //
    transfer_encoding_chunked: bool = false,

    //
    // Whether the last transfer-encoding token read was chunked, which is
    // the position chunked must hold for the framing to be chunked.
    //
    transfer_encoding_last_chunked: bool = false,

    //
    // Whether a connection field carried the close token.
    //
    connection_close: bool = false,

    //
    // Whether a connection field carried the keep-alive token.
    //
    connection_keep_alive: bool = false,

    //
    // Whether a connection field carried the upgrade token.
    //
    connection_upgrade: bool = false,

    //
    // Whether an upgrade field arrived in the current head.
    //
    upgrade_field_seen: bool = false,

    //
    // Whether an expect field asked for 100-continue in the current head.
    //
    expect_continue_seen: bool = false,

    //
    // The body bytes still to read for a content-length body.
    //
    body_remaining: u64 = 0,

    //
    // The data bytes still to read for the chunk being read.
    //
    chunk_remaining: u64 = 0,

    //
    // Creates a parser from its options, replacing a zero head limit with
    // the default as Node.js does. The parser starts at a start line with
    // an empty buffer and owns no allocation until bytes are fed.
    //
    pub fn init(options: ParserOptions) Parser {
        assert(max_header_size_default == 16384);
        assert(max_header_pairs_default == 1000);
        var max_header_size = options.max_header_size;
        if (max_header_size == 0) {
            max_header_size = max_header_size_default;
        }
        assert(max_header_size > 0);
        return .{
            .kind = options.kind,
            .max_header_size = max_header_size,
            .max_header_pairs = options.max_header_pairs,
            .lenient = options.lenient,
        };
    }

    //
    // Frees the buffer and the partly read head and trailer pairs a parser
    // owns, with the allocator the caller fed it through. Events already
    // delivered own their strings and are freed through event_deinit, not
    // here.
    //
    pub fn deinit(parser: *Parser, gpa: Allocator) void {
        assert(parser.buffer_offset <= parser.buffer.items.len);
        assert(parser.head_bytes >= 0);
        parser.buffer.deinit(gpa);
        __free_pending(parser, gpa);
        parser.pending_headers.deinit(gpa);
        parser.pending_trailers.deinit(gpa);
        parser.* = Parser.init(.{
            .kind = parser.kind,
        });
        assert(parser.buffer.items.len == 0);
    }

    //
    // Returns the parser to its starting state for a new connection,
    // keeping its options and dropping buffered bytes, the partly read
    // head and the recorded request method. A caller resets after a parse
    // failure or an upgrade before reading HTTP on the parser again.
    //
    pub fn reset(parser: *Parser, gpa: Allocator) void {
        assert(parser.buffer_offset <= parser.buffer.items.len);
        assert(parser.max_header_size > 0);
        const kind = parser.kind;
        const max_header_size = parser.max_header_size;
        const max_header_pairs = parser.max_header_pairs;
        const lenient = parser.lenient;
        __free_pending(parser, gpa);
        parser.buffer.clearRetainingCapacity();
        const kept_buffer = parser.buffer;
        const kept_headers = parser.pending_headers;
        const kept_trailers = parser.pending_trailers;
        parser.* = .{
            .kind = kind,
            .max_header_size = max_header_size,
            .max_header_pairs = max_header_pairs,
            .lenient = lenient,
            .buffer = kept_buffer,
            .pending_headers = kept_headers,
            .pending_trailers = kept_trailers,
        };
        assert(parser.state == .start_line);
        assert(parser.buffer.items.len == 0);
    }

    //
    // Records the method of the request whose response a response parser is
    // about to read, so a response to HEAD is framed with no body and a
    // response to CONNECT switches to the tunnel. A client calls it before
    // the response head arrives; the recording clears when the final
    // response completes and stays through interim informational
    // responses. Letter case is significant, as it is for a method on the
    // wire.
    //
    pub fn expect_response(parser: *Parser, method: []const u8) void {
        assert(method.len > 0);
        assert(parser.kind == .response or parser.kind == .request);
        parser.response_to_head = std.mem.eql(u8, method, "HEAD");
        parser.response_to_connect = std.mem.eql(u8, method, "CONNECT");
        assert(!parser.response_to_head or !parser.response_to_connect);
    }

    //
    // Adds fed bytes to the parser buffer for next_event to consume. Bytes
    // may split a message at any point, including inside a line ending, and
    // may carry several pipelined messages at once. Feeding after
    // Parser.finish or after a parse failure is a caller error the module
    // layer prevents by closing the connection.
    //
    pub fn feed(parser: *Parser, gpa: Allocator, bytes: []const u8) Allocator.Error!void {
        assert(!parser.finished);
        assert(parser.state != .failed);
        __compact(parser);
        try parser.buffer.appendSlice(gpa, bytes);
        assert(parser.buffer_offset == 0);
        assert(parser.buffer.items.len >= bytes.len);
    }

    //
    // Reports that the connection closed and no more bytes will arrive.
    // The next next_event call then completes a body that ends at close,
    // fails a partly read message with the end of file failure, and
    // returns the none event when no message was partly read.
    //
    pub fn finish(parser: *Parser) void {
        assert(parser.buffer_offset <= parser.buffer.items.len);
        assert(parser.max_header_size > 0);
        parser.finished = true;
        assert(parser.finished);
    }

    //
    // Returns the fed bytes the parser has not consumed, borrowed from the
    // parser buffer until the next feed or next_event call. After an
    // upgrade the leftover is the new protocol's first bytes, and after a
    // parse failure it is the input from the failure point on, which
    // Node.js carries on the error as the raw packet.
    //
    pub fn leftover(parser: *const Parser) []const u8 {
        assert(parser.buffer_offset <= parser.buffer.items.len);
        assert(parser.max_header_size > 0);
        const bytes = parser.buffer.items[@intCast(parser.buffer_offset)..];
        assert(bytes.len + parser.buffer_offset == parser.buffer.items.len);
        return bytes;
    }

    //
    // Copies the leftover bytes into an owned slice and removes them from
    // the parser, so a caller handing the connection to an upgraded
    // protocol passes the first bytes along. The returned slice is freed
    // with the same allocator.
    //
    pub fn take_leftover(parser: *Parser, gpa: Allocator) Allocator.Error![]u8 {
        assert(parser.buffer_offset <= parser.buffer.items.len);
        assert(parser.max_header_size > 0);
        const bytes = try gpa.dupe(u8, parser.leftover());
        parser.buffer.clearRetainingCapacity();
        parser.buffer_offset = 0;
        assert(parser.leftover().len == 0);
        return bytes;
    }

    //
    // Reads the next event from the fed bytes, consuming what it uses and
    // keeping the rest buffered for the following call. The none event
    // means more bytes are needed, or the connection switched protocol, or
    // a parse failure was already delivered. The only failure this call
    // reports as an error is running out of memory; input that does not
    // follow HTTP arrives as a parse_error event carrying the llhttp
    // reason and code. Every returned event is freed with event_deinit.
    //
    pub fn next_event(parser: *Parser, gpa: Allocator) Allocator.Error!Event {
        assert(parser.buffer_offset <= parser.buffer.items.len);
        assert(parser.max_header_size > 0);
        var steps: u32 = 0;
        while (steps < 100000) {
            steps += 1;
            if (parser.complete_pending) {
                parser.complete_pending = false;
                if (parser.upgrade_after_complete) {
                    parser.upgrade_after_complete = false;
                    parser.state = .upgraded;
                } else {
                    parser.state = .start_line;
                }
                if (!parser.complete_is_interim) {
                    parser.response_to_head = false;
                    parser.response_to_connect = false;
                }
                parser.complete_is_interim = false;
                __clear_message(parser, gpa);
                return .message_complete;
            }
            switch (parser.state) {
                .upgraded, .failed => {
                    return .none;
                },
                .start_line => {
                    const outcome = try __read_start_line(parser, gpa);
                    if (outcome) |event| {
                        return event;
                    }
                },
                .headers => {
                    const outcome = try __read_header_line(parser, gpa, false);
                    if (outcome) |event| {
                        return event;
                    }
                },
                .trailers => {
                    const outcome = try __read_header_line(parser, gpa, true);
                    if (outcome) |event| {
                        return event;
                    }
                },
                .body_content_length => {
                    const outcome = try __read_body_piece(parser, gpa);
                    if (outcome) |event| {
                        return event;
                    }
                },
                .body_until_close => {
                    const outcome = try __read_close_body_piece(parser, gpa);
                    if (outcome) |event| {
                        return event;
                    }
                },
                .body_chunk_size => {
                    const outcome = try __read_chunk_size(parser, gpa);
                    if (outcome) |event| {
                        return event;
                    }
                },
                .body_chunk_data => {
                    const outcome = try __read_chunk_piece(parser, gpa);
                    if (outcome) |event| {
                        return event;
                    }
                },
                .body_chunk_data_crlf => {
                    const outcome = try __read_chunk_crlf(parser, gpa);
                    if (outcome) |event| {
                        return event;
                    }
                },
            }
        }
        assert(steps >= 100000);
        return .none;
    }
};

//
// Moves the unconsumed bytes of a parser buffer to the front and drops the
// consumed prefix, so feeding a long lived connection does not grow the
// buffer with dead space. The leftover bytes keep their order and content.
//
pub fn __compact(parser: *Parser) void {
    assert(parser.buffer_offset <= parser.buffer.items.len);
    assert(parser.max_header_size > 0);
    if (parser.buffer_offset == 0) {
        return;
    }
    const leftover_len = parser.buffer.items.len - @as(usize, @intCast(parser.buffer_offset));
    std.mem.copyForwards(
        u8,
        parser.buffer.items[0..leftover_len],
        parser.buffer.items[@intCast(parser.buffer_offset)..],
    );
    parser.buffer.shrinkRetainingCapacity(leftover_len);
    parser.buffer_offset = 0;
    assert(parser.buffer.items.len == leftover_len);
}

//
// Advances a parser past a count of consumed bytes. The bytes stay in the
// buffer as dead space until the next feed compacts them away, which keeps
// a borrowed line slice valid while the line is being read.
//
pub fn __consume(parser: *Parser, count: u64) void {
    assert(count <= parser.leftover().len);
    assert(parser.buffer_offset <= parser.buffer.items.len);
    parser.buffer_offset += count;
    assert(parser.buffer_offset <= parser.buffer.items.len);
}

//
// Frees the owned strings and collected pairs of the partly read message
// and clears every per message summary, leaving the parser ready for the
// next message or for deinit. Lists keep their capacity for reuse.
//
pub fn __clear_message(parser: *Parser, gpa: Allocator) void {
    assert(parser.buffer_offset <= parser.buffer.items.len);
    assert(parser.max_header_size > 0);
    if (parser.pending_method) |method| {
        gpa.free(method);
        parser.pending_method = null;
    }
    if (parser.pending_url) |url| {
        gpa.free(url);
        parser.pending_url = null;
    }
    if (parser.pending_status_message) |message| {
        gpa.free(message);
        parser.pending_status_message = null;
    }
    for (parser.pending_headers.items) |pair| {
        gpa.free(pair.name);
        gpa.free(pair.value);
    }
    parser.pending_headers.clearRetainingCapacity();
    for (parser.pending_trailers.items) |pair| {
        gpa.free(pair.name);
        gpa.free(pair.value);
    }
    parser.pending_trailers.clearRetainingCapacity();
    parser.pending_status_code = 0;
    parser.pending_version_major = 0;
    parser.pending_version_minor = 0;
    parser.head_bytes = 0;
    parser.content_length_seen = false;
    parser.content_length_value = 0;
    parser.transfer_encoding_seen = false;
    parser.transfer_encoding_chunked = false;
    parser.transfer_encoding_last_chunked = false;
    parser.connection_close = false;
    parser.connection_keep_alive = false;
    parser.connection_upgrade = false;
    parser.upgrade_field_seen = false;
    parser.expect_continue_seen = false;
    parser.body_remaining = 0;
    parser.chunk_remaining = 0;
    assert(parser.pending_headers.items.len == 0);
}

//
// Frees the partly read message on the deinit and reset paths, where the
// lists themselves are released or kept by the caller of this helper.
//
pub fn __free_pending(parser: *Parser, gpa: Allocator) void {
    assert(parser.buffer_offset <= parser.buffer.items.len);
    assert(parser.max_header_size > 0);
    __clear_message(parser, gpa);
    assert(parser.pending_method == null);
}

//
// Ends reading with a parse failure event carrying an llhttp reason and
// code, clearing the partly read message. The parser stays in the failed
// state, returning the none event, until it is reset.
//
pub fn __fail(parser: *Parser, gpa: Allocator, reason: []const u8, code: []const u8) Event {
    assert(code.len > 0);
    assert(parser.max_header_size > 0);
    __clear_message(parser, gpa);
    parser.complete_pending = false;
    parser.upgrade_after_complete = false;
    parser.state = .failed;
    assert(parser.state == .failed);
    return .{
        .parse_error = .{
            .reason = reason,
            .code = code,
        },
    };
}

//
// Ends reading with the end of file failure Node.js reports when a
// connection closes inside a message: an empty reason and the
// HPE_INVALID_EOF_STATE code.
//
pub fn __fail_eof(parser: *Parser, gpa: Allocator) Event {
    assert(parser.finished);
    assert(parser.max_header_size > 0);
    return __fail(parser, gpa, "", "HPE_INVALID_EOF_STATE");
}

//
// Ends reading with the header overflow failure llhttp reports when a head
// grows past the size limit.
//
pub fn __fail_header_overflow(parser: *Parser, gpa: Allocator) Event {
    assert(parser.max_header_size > 0);
    assert(parser.head_bytes >= 0);
    return __fail(parser, gpa, "Header overflow", "HPE_HEADER_OVERFLOW");
}

//
// Holds one complete line found in a parser buffer: the line text without
// its ending, the total byte count the line and ending occupy, and whether
// the ending was a bare line feed with no carriage return before it. The
// text borrows the parser buffer and stays valid until the next feed.
//
pub const __Line = struct {
    //
    // The line text without its ending, borrowed from the parser buffer.
    //
    text: []const u8,

    //
    // The byte count of the text and its ending together, for consuming
    // and for the head size limit.
    //
    total: u64,

    //
    // Whether the line ended with a bare line feed, which strict parsing
    // refuses and lenient parsing accepts.
    //
    bare_lf: bool,
};

//
// Finds the first complete line in the parser leftover, or null when no
// line feed has arrived yet. A carriage return directly before the line
// feed belongs to the ending and is left out of the text.
//
pub fn __peek_line(parser: *const Parser) ?__Line {
    assert(parser.buffer_offset <= parser.buffer.items.len);
    assert(parser.max_header_size > 0);
    const bytes = parser.leftover();
    const newline_index = std.mem.indexOfScalar(u8, bytes, '\n') orelse {
        return null;
    };
    var text_end: u64 = newline_index;
    var bare_lf = true;
    if (newline_index > 0 and bytes[newline_index - 1] == '\r') {
        text_end = newline_index - 1;
        bare_lf = false;
    }
    assert(text_end <= newline_index);
    return .{
        .text = bytes[0..@intCast(text_end)],
        .total = newline_index + 1,
        .bare_lf = bare_lf,
    };
}

//
// Holds the outcome of reading a version of the form digit, dot, digit:
// either the two digits and the index just past them, or the llhttp
// failure the version text earns.
//
pub const __VersionOutcome = struct {
    //
    // The major version digit, valid when failure is null.
    //
    major: u8 = 0,

    //
    // The minor version digit, valid when failure is null.
    //
    minor: u8 = 0,

    //
    // The index just past the minor digit in the text that was read.
    //
    rest_index: u64 = 0,

    //
    // The failure the version text earns, or null when it read cleanly.
    //
    failure: ?ParseFailure = null,
};

//
// Reads a version of the form digit, dot, digit from the start of a text,
// following llhttp: a missing dot earns the Expected dot reason, and a
// version outside 0.9, 1.0, 1.1 and 2.0 earns the Invalid HTTP version
// reason, which covers the versions llhttp accepts in a start line.
//
pub fn __read_version(text: []const u8) __VersionOutcome {
    assert(text.len >= 0);
    assert("HTTP/".len == 5);
    if (text.len == 0 or text[0] < '0' or text[0] > '9') {
        return .{
            .failure = .{
                .reason = "Invalid HTTP version",
                .code = "HPE_INVALID_VERSION",
            },
        };
    }
    if (text.len < 2 or text[1] != '.') {
        return .{
            .failure = .{
                .reason = "Expected dot",
                .code = "HPE_INVALID_VERSION",
            },
        };
    }
    if (text.len < 3 or text[2] < '0' or text[2] > '9') {
        return .{
            .failure = .{
                .reason = "Invalid HTTP version",
                .code = "HPE_INVALID_VERSION",
            },
        };
    }
    const major = text[0] - '0';
    const minor = text[2] - '0';
    var known = false;
    if (major == 0 and minor == 9) {
        known = true;
    }
    if (major == 1 and minor == 0) {
        known = true;
    }
    if (major == 1 and minor == 1) {
        known = true;
    }
    if (major == 2 and minor == 0) {
        known = true;
    }
    if (!known) {
        return .{
            .failure = .{
                .reason = "Invalid HTTP version",
                .code = "HPE_INVALID_VERSION",
            },
        };
    }
    assert(major <= 2);
    return .{
        .major = major,
        .minor = minor,
        .rest_index = 3,
    };
}

//
// Reads a request line into the partly read head, following llhttp: the
// method must be one of the methods table with a space after it, the target
// must be visible ASCII, and the version, when present, must be an HTTP
// version llhttp accepts. A line with no version is HTTP/0.9. The PRI
// method earns the pause failure llhttp gives the HTTP/2 connection
// preface. Returns the failure the line earns, or null when it read
// cleanly, and reports only running out of memory as an error.
//
pub fn __read_request_line(
    parser: *Parser,
    gpa: Allocator,
    line: []const u8,
) Allocator.Error!?ParseFailure {
    assert(parser.kind == .request);
    assert(line.len > 0);
    var index: u64 = 0;
    while (index < line.len and is_http_token_char(line[@intCast(index)])) {
        index += 1;
    }
    if (index == 0) {
        return .{
            .reason = "Invalid method encountered",
            .code = "HPE_INVALID_METHOD",
        };
    }
    if (index >= line.len) {
        return .{
            .reason = "Expected space after method",
            .code = "HPE_INVALID_METHOD",
        };
    }
    if (line[@intCast(index)] == '\t') {
        return .{
            .reason = "Expected space after method",
            .code = "HPE_INVALID_METHOD",
        };
    }
    if (line[@intCast(index)] != ' ') {
        return .{
            .reason = "Invalid method encountered",
            .code = "HPE_INVALID_METHOD",
        };
    }
    const method = line[0..@intCast(index)];
    if (std.mem.eql(u8, method, "PRI")) {
        return .{
            .reason = "Pause on PRI/Upgrade",
            .code = "HPE_PAUSED_H2_UPGRADE",
        };
    }
    if (!is_known_method(method)) {
        return .{
            .reason = "Invalid method encountered",
            .code = "HPE_INVALID_METHOD",
        };
    }
    while (index < line.len and line[@intCast(index)] == ' ') {
        index += 1;
    }
    const url_start = index;
    while (index < line.len and line[@intCast(index)] != ' ') {
        index += 1;
    }
    const url = line[@intCast(url_start)..@intCast(index)];
    if (url.len == 0) {
        return .{
            .reason = "Unexpected char in url schema",
            .code = "HPE_INVALID_URL",
        };
    }
    if (std.mem.startsWith(u8, url, "HTTP/")) {
        return .{
            .reason = "Unexpected char in url schema",
            .code = "HPE_INVALID_URL",
        };
    }
    for (url) |byte| {
        if (byte <= 0x20 or byte >= 0x7f) {
            return .{
                .reason = "Invalid char in url path",
                .code = "HPE_INVALID_URL",
            };
        }
    }
    var major: u8 = 0;
    var minor: u8 = 9;
    while (index < line.len and line[@intCast(index)] == ' ') {
        index += 1;
    }
    if (index < line.len) {
        const version_text = line[@intCast(index)..];
        if (!std.mem.startsWith(u8, version_text, "HTTP/")) {
            return .{
                .reason = "Expected HTTP/, RTSP/ or ICE/",
                .code = "HPE_INVALID_CONSTANT",
            };
        }
        const outcome = __read_version(version_text[5..]);
        if (outcome.failure) |failure| {
            return failure;
        }
        if (version_text.len != 5 + outcome.rest_index) {
            return .{
                .reason = "Expected CRLF after version",
                .code = "HPE_INVALID_VERSION",
            };
        }
        major = outcome.major;
        minor = outcome.minor;
    }
    const method_copy = try gpa.dupe(u8, method);
    errdefer gpa.free(method_copy);
    const url_copy = try gpa.dupe(u8, url);
    parser.pending_method = method_copy;
    parser.pending_url = url_copy;
    parser.pending_version_major = major;
    parser.pending_version_minor = minor;
    assert(parser.pending_method != null);
    assert(parser.pending_url != null);
    return null;
}

//
// Reads a status line into the partly read head, following llhttp: the
// line opens with HTTP/, RTSP/ or ICE/ and a version llhttp accepts, then
// a three digit status code and an optional status message. A two digit
// code earns the Invalid status code reason and a four digit code earns
// the Invalid response status reason. The message may carry control bytes
// other than NUL and DEL, as llhttp delivers them; the reason for refusing
// those two is an approximation of the llhttp reason. Returns the failure
// the line earns, or null when it read cleanly.
//
pub fn __read_status_line(
    parser: *Parser,
    gpa: Allocator,
    line: []const u8,
) Allocator.Error!?ParseFailure {
    assert(parser.kind == .response);
    assert(line.len >= 0);
    var prefix_len: u64 = 0;
    if (std.mem.startsWith(u8, line, "HTTP/")) {
        prefix_len = 5;
    }
    if (std.mem.startsWith(u8, line, "RTSP/")) {
        prefix_len = 5;
    }
    if (std.mem.startsWith(u8, line, "ICE/")) {
        prefix_len = 4;
    }
    if (prefix_len == 0) {
        return .{
            .reason = "Expected HTTP/, RTSP/ or ICE/",
            .code = "HPE_INVALID_CONSTANT",
        };
    }
    const outcome = __read_version(line[@intCast(prefix_len)..]);
    if (outcome.failure) |failure| {
        return failure;
    }
    var index = prefix_len + outcome.rest_index;
    if (index >= line.len or line[@intCast(index)] != ' ') {
        return .{
            .reason = "Invalid status code",
            .code = "HPE_INVALID_STATUS",
        };
    }
    while (index < line.len and line[@intCast(index)] == ' ') {
        index += 1;
    }
    const code_start = index;
    var code: u32 = 0;
    while (index < line.len and line[@intCast(index)] >= '0' and line[@intCast(index)] <= '9') {
        code = code * 10 + (line[@intCast(index)] - '0');
        index += 1;
        if (index - code_start > 4) {
            break;
        }
    }
    const digit_count = index - code_start;
    if (digit_count < 3) {
        return .{
            .reason = "Invalid status code",
            .code = "HPE_INVALID_STATUS",
        };
    }
    if (digit_count > 3) {
        return .{
            .reason = "Invalid response status",
            .code = "HPE_INVALID_STATUS",
        };
    }
    if (code < 100) {
        return .{
            .reason = "Invalid status code",
            .code = "HPE_INVALID_STATUS",
        };
    }
    var message: []const u8 = "";
    if (index < line.len) {
        if (line[@intCast(index)] != ' ') {
            return .{
                .reason = "Invalid response status",
                .code = "HPE_INVALID_STATUS",
            };
        }
        message = line[@intCast(index + 1)..];
    }
    for (message) |byte| {
        if (byte == 0 or byte == 0x7f) {
            return .{
                .reason = "Invalid character in status message",
                .code = "HPE_INVALID_STATUS",
            };
        }
    }
    const message_copy = try gpa.dupe(u8, message);
    parser.pending_status_message = message_copy;
    parser.pending_status_code = @intCast(code);
    parser.pending_version_major = outcome.major;
    parser.pending_version_minor = outcome.minor;
    assert(parser.pending_status_code >= 100);
    assert(parser.pending_status_message != null);
    return null;
}

//
// Checks a partly arrived start line for input llhttp refuses before the
// line ending arrives, so garbage fails without waiting for a line feed: a
// response line that cannot open with HTTP/, RTSP/ or ICE/, and a request
// line whose method carries a refused byte or a tab. Returns the failure,
// or null when the partial line may still read cleanly.
//
pub fn __partial_start_failure(parser: *const Parser) ?ParseFailure {
    assert(parser.state == .start_line);
    assert(parser.max_header_size > 0);
    const bytes = parser.leftover();
    if (bytes.len == 0) {
        return null;
    }
    if (bytes[0] == '\r' or bytes[0] == '\n') {
        return null;
    }
    if (parser.kind == .response) {
        const prefixes = [_][]const u8{ "HTTP/", "RTSP/", "ICE/" };
        for (prefixes) |prefix| {
            if (std.mem.startsWith(u8, bytes, prefix)) {
                return null;
            }
            if (std.mem.startsWith(u8, prefix, bytes)) {
                return null;
            }
        }
        return .{
            .reason = "Expected HTTP/, RTSP/ or ICE/",
            .code = "HPE_INVALID_CONSTANT",
        };
    }
    var index: u64 = 0;
    while (index < bytes.len and is_http_token_char(bytes[@intCast(index)])) {
        index += 1;
    }
    if (index >= bytes.len) {
        return null;
    }
    if (bytes[@intCast(index)] == ' ') {
        return null;
    }
    if (bytes[@intCast(index)] == '\t') {
        return .{
            .reason = "Expected space after method",
            .code = "HPE_INVALID_METHOD",
        };
    }
    return .{
        .reason = "Invalid method encountered",
        .code = "HPE_INVALID_METHOD",
    };
}

//
// Reads one start line when a complete line is buffered, skipping empty
// lines before it as llhttp does, and moves the parser to reading header
// lines. Returns an event when reading ends in a failure or must wait for
// more bytes, and null when the start line read cleanly and the caller
// should keep reading events from the same buffer.
//
pub fn __read_start_line(parser: *Parser, gpa: Allocator) Allocator.Error!?Event {
    assert(parser.state == .start_line);
    assert(parser.max_header_size > 0);
    const line = __peek_line(parser) orelse {
        if (parser.leftover().len > parser.max_header_size) {
            return __fail_header_overflow(parser, gpa);
        }
        if (parser.finished) {
            if (parser.leftover().len == 0) {
                return .none;
            }
            return __fail_eof(parser, gpa);
        }
        if (__partial_start_failure(parser)) |failure| {
            return __fail(parser, gpa, failure.reason, failure.code);
        }
        return .none;
    };
    if (line.text.len == 0) {
        __consume(parser, line.total);
        return null;
    }
    parser.head_bytes += line.total;
    if (parser.head_bytes > parser.max_header_size) {
        return __fail_header_overflow(parser, gpa);
    }
    var failure: ?ParseFailure = null;
    if (parser.kind == .request) {
        failure = try __read_request_line(parser, gpa, line.text);
    } else {
        failure = try __read_status_line(parser, gpa, line.text);
    }
    __consume(parser, line.total);
    if (failure) |found| {
        return __fail(parser, gpa, found.reason, found.code);
    }
    if (line.bare_lf and !parser.lenient) {
        return __fail(parser, gpa, "Expected CRLF after version", "HPE_INVALID_VERSION");
    }
    parser.state = .headers;
    assert(parser.state == .headers);
    return null;
}

//
// Records one header field in the framing summary of the partly read head,
// following llhttp: a second content-length field, a content-length value
// that is not digits, an overflowing content-length, a content-length
// beside transfer-encoding and a transfer-encoding token after chunked
// each earn their llhttp failure as the field arrives. Connection tokens,
// an upgrade field and a 100-continue expectation are recorded for the
// decisions at the end of the head. Returns the failure, or null when the
// field recorded cleanly.
//
pub fn __note_header(
    parser: *Parser,
    name: []const u8,
    value: []const u8,
) ?ParseFailure {
    assert(name.len > 0);
    assert(parser.max_header_size > 0);
    if (ascii_equal_ignore_case(name, "content-length")) {
        if (parser.content_length_seen) {
            return .{
                .reason = "Duplicate Content-Length",
                .code = "HPE_UNEXPECTED_CONTENT_LENGTH",
            };
        }
        if (parser.transfer_encoding_seen) {
            return .{
                .reason = "Content-Length can't be present with Transfer-Encoding",
                .code = "HPE_INVALID_CONTENT_LENGTH",
            };
        }
        if (value.len == 0) {
            return .{
                .reason = "Invalid character in Content-Length",
                .code = "HPE_INVALID_CONTENT_LENGTH",
            };
        }
        var length: u64 = 0;
        for (value) |byte| {
            if (byte < '0' or byte > '9') {
                return .{
                    .reason = "Invalid character in Content-Length",
                    .code = "HPE_INVALID_CONTENT_LENGTH",
                };
            }
            const digit: u64 = byte - '0';
            if (length > (std.math.maxInt(u64) - digit) / 10) {
                return .{
                    .reason = "Content-Length overflow",
                    .code = "HPE_INVALID_CONTENT_LENGTH",
                };
            }
            length = length * 10 + digit;
        }
        parser.content_length_seen = true;
        parser.content_length_value = length;
        return null;
    }
    if (ascii_equal_ignore_case(name, "transfer-encoding")) {
        if (parser.content_length_seen) {
            return .{
                .reason = "Content-Length can't be present with Transfer-Encoding",
                .code = "HPE_INVALID_CONTENT_LENGTH",
            };
        }
        parser.transfer_encoding_seen = true;
        var start: u64 = 0;
        while (start <= value.len) {
            var end = start;
            while (end < value.len and value[@intCast(end)] != ',') {
                end += 1;
            }
            const token = trim_space_tab(value[@intCast(start)..@intCast(end)]);
            if (token.len > 0) {
                if (ascii_equal_ignore_case(token, "chunked")) {
                    parser.transfer_encoding_chunked = true;
                    parser.transfer_encoding_last_chunked = true;
                } else {
                    if (parser.transfer_encoding_chunked) {
                        return .{
                            .reason = "Invalid `Transfer-Encoding` header value",
                            .code = "HPE_INVALID_TRANSFER_ENCODING",
                        };
                    }
                    parser.transfer_encoding_last_chunked = false;
                }
            }
            if (end >= value.len) {
                break;
            }
            start = end + 1;
        }
        return null;
    }
    if (ascii_equal_ignore_case(name, "connection")) {
        if (header_value_has_token(value, "close")) {
            parser.connection_close = true;
        }
        if (header_value_has_token(value, "keep-alive")) {
            parser.connection_keep_alive = true;
        }
        if (header_value_has_token(value, "upgrade")) {
            parser.connection_upgrade = true;
        }
        return null;
    }
    if (ascii_equal_ignore_case(name, "upgrade")) {
        parser.upgrade_field_seen = true;
        return null;
    }
    if (ascii_equal_ignore_case(name, "expect")) {
        if (value_has_word(value, "100-continue")) {
            parser.expect_continue_seen = true;
        }
        return null;
    }
    assert(name.len > 0);
    return null;
}

//
// Works out the body framing, keep-alive and upgrade decisions for a head
// whose header lines are complete, following llhttp, and builds the head
// event from the partly read head. A request with a transfer-encoding that
// does not end in chunked earns its llhttp failure here, while a response
// with such an encoding is framed by connection close. The parser state
// moves to the body the framing describes, or a message_complete event is
// queued behind the head when there is no body.
//
pub fn __finish_head(parser: *Parser, gpa: Allocator) Allocator.Error!Event {
    assert(parser.state == .headers);
    assert(parser.max_header_size > 0);
    var framing: BodyFraming = .none;
    var upgrade = false;
    var is_connect_request = false;
    if (parser.pending_method) |method| {
        is_connect_request = std.mem.eql(u8, method, "CONNECT");
    }
    if (is_connect_request or parser.response_to_connect) {
        framing = .tunnel;
        upgrade = true;
    } else {
        if (parser.kind == .response and parser.pending_status_code == 101) {
            framing = .tunnel;
            upgrade = true;
        } else {
            if (parser.connection_upgrade and parser.upgrade_field_seen) {
                framing = .tunnel;
                upgrade = true;
            }
        }
    }
    if (!upgrade) {
        if (parser.kind == .request) {
            if (parser.transfer_encoding_seen) {
                if (!parser.transfer_encoding_last_chunked) {
                    return __fail(
                        parser,
                        gpa,
                        "Request has invalid `Transfer-Encoding`",
                        "HPE_INVALID_TRANSFER_ENCODING",
                    );
                }
                framing = .chunked;
            } else {
                if (parser.content_length_seen) {
                    framing = .content_length;
                }
            }
        } else {
            var no_body = status_has_no_body(parser.pending_status_code);
            if (parser.response_to_head) {
                no_body = true;
            }
            if (no_body) {
                framing = .none;
            } else {
                if (parser.transfer_encoding_seen and parser.transfer_encoding_last_chunked) {
                    framing = .chunked;
                } else {
                    if (parser.content_length_seen) {
                        framing = .content_length;
                    } else {
                        framing = .until_close;
                    }
                }
            }
        }
    }
    var keep_alive = false;
    if (parser.pending_version_major > 0 and !parser.connection_close) {
        if (parser.pending_version_major > 1 or parser.pending_version_minor >= 1) {
            keep_alive = true;
        } else {
            keep_alive = parser.connection_keep_alive;
        }
    }
    if (framing == .until_close or framing == .tunnel) {
        keep_alive = false;
    }
    const headers = try parser.pending_headers.toOwnedSlice(gpa);
    errdefer header_pairs_deinit(gpa, headers);
    var content_length: ?u64 = null;
    if (parser.content_length_seen) {
        content_length = parser.content_length_value;
    }
    const head = Head{
        .kind = parser.kind,
        .method = parser.pending_method,
        .url = parser.pending_url,
        .status_code = parser.pending_status_code,
        .status_message = parser.pending_status_message,
        .version_major = parser.pending_version_major,
        .version_minor = parser.pending_version_minor,
        .headers = headers,
        .framing = framing,
        .content_length = content_length,
        .keep_alive = keep_alive,
        .upgrade = upgrade,
        .expect_continue = parser.expect_continue_seen and parser.kind == .request,
    };
    parser.pending_method = null;
    parser.pending_url = null;
    parser.pending_status_message = null;
    parser.head_bytes = 0;
    switch (framing) {
        .none, .tunnel => {
            parser.complete_pending = true;
            parser.upgrade_after_complete = framing == .tunnel;
            parser.complete_is_interim = false;
            if (parser.kind == .response and is_informational_status(head.status_code)) {
                if (head.status_code != 101) {
                    parser.complete_is_interim = true;
                }
            }
            parser.state = .headers;
        },
        .content_length => {
            parser.body_remaining = parser.content_length_value;
            if (parser.body_remaining == 0) {
                parser.complete_pending = true;
            }
            parser.state = .body_content_length;
        },
        .chunked => {
            parser.state = .body_chunk_size;
        },
        .until_close => {
            parser.state = .body_until_close;
        },
    }
    assert(head.headers.len >= 0);
    return .{
        .head = head,
    };
}

//
// Collects one header or trailer pair into the partly read list when the
// collected pair limit allows it, copying the name and value. A pair past
// the limit is dropped, as Node.js drops it, after the framing summary has
// already recorded it. Returns true when the pair was collected.
//
pub fn __collect_pair(
    parser: *Parser,
    gpa: Allocator,
    is_trailer: bool,
    name: []const u8,
    value: []const u8,
) Allocator.Error!bool {
    assert(name.len > 0);
    assert(parser.max_header_size > 0);
    var list = &parser.pending_headers;
    if (is_trailer) {
        list = &parser.pending_trailers;
    }
    if (parser.max_header_pairs > 0 and list.items.len >= parser.max_header_pairs) {
        return false;
    }
    const name_copy = try gpa.dupe(u8, name);
    errdefer gpa.free(name_copy);
    const value_copy = try gpa.dupe(u8, value);
    errdefer gpa.free(value_copy);
    try list.append(gpa, .{
        .name = name_copy,
        .value = value_copy,
    });
    assert(list.items.len > 0);
    return true;
}

//
// Reads one header line, or one trailer line when is_trailer is set, when
// a complete line is buffered. The empty line ends the block: a head ends
// in the head event and a trailer block ends in the trailers event when it
// collected a pair, with message_complete queued behind either. A folded
// continuation line, a name that is not a token, a missing colon and a
// refused value byte earn their llhttp failures in strict mode; lenient
// mode accepts a fold, spaces before the colon and the lenient value rule.
// Returns an event when one is ready or reading must wait, and null when a
// line read cleanly and the caller should keep reading from the buffer.
//
pub fn __read_header_line(
    parser: *Parser,
    gpa: Allocator,
    is_trailer: bool,
) Allocator.Error!?Event {
    assert(parser.state == .headers or parser.state == .trailers);
    assert(parser.max_header_size > 0);
    const line = __peek_line(parser) orelse {
        if (parser.head_bytes + parser.leftover().len > parser.max_header_size) {
            return __fail_header_overflow(parser, gpa);
        }
        if (parser.finished) {
            return __fail_eof(parser, gpa);
        }
        return .none;
    };
    parser.head_bytes += line.total;
    if (parser.head_bytes > parser.max_header_size) {
        return __fail_header_overflow(parser, gpa);
    }
    if (line.text.len == 0) {
        __consume(parser, line.total);
        if (line.bare_lf and !parser.lenient) {
            return __fail(
                parser,
                gpa,
                "Missing expected LF after header value",
                "HPE_LF_EXPECTED",
            );
        }
        if (is_trailer) {
            parser.complete_pending = true;
            if (parser.pending_trailers.items.len > 0) {
                const trailers = try parser.pending_trailers.toOwnedSlice(gpa);
                assert(trailers.len > 0);
                return .{
                    .trailers = trailers,
                };
            }
            return null;
        }
        return try __finish_head(parser, gpa);
    }
    if (is_space_or_tab(line.text[0])) {
        __consume(parser, line.total);
        if (!parser.lenient) {
            return __fail(
                parser,
                gpa,
                "Unexpected whitespace after header value",
                "HPE_INVALID_HEADER_TOKEN",
            );
        }
        var list = &parser.pending_headers;
        if (is_trailer) {
            list = &parser.pending_trailers;
        }
        if (list.items.len == 0) {
            return __fail(
                parser,
                gpa,
                "Unexpected whitespace after header value",
                "HPE_INVALID_HEADER_TOKEN",
            );
        }
        const folded = trim_space_tab(line.text);
        const last = &list.items[list.items.len - 1];
        const joined = try std.fmt.allocPrint(gpa, "{s} {s}", .{ last.value, folded });
        gpa.free(last.value);
        last.value = joined;
        return null;
    }
    var index: u64 = 0;
    while (index < line.text.len and is_http_token_char(line.text[@intCast(index)])) {
        index += 1;
    }
    const name = line.text[0..@intCast(index)];
    var colon_index = index;
    if (parser.lenient) {
        while (colon_index < line.text.len and is_space_or_tab(line.text[@intCast(colon_index)])) {
            colon_index += 1;
        }
    }
    if (name.len == 0 or colon_index >= line.text.len or line.text[@intCast(colon_index)] != ':') {
        __consume(parser, line.total);
        return __fail(parser, gpa, "Invalid header token", "HPE_INVALID_HEADER_TOKEN");
    }
    const value = trim_space_tab(line.text[@intCast(colon_index + 1)..]);
    if (check_invalid_header_char(value, parser.lenient)) {
        __consume(parser, line.total);
        return __fail(parser, gpa, "Invalid header value char", "HPE_INVALID_HEADER_TOKEN");
    }
    if (line.bare_lf and !parser.lenient) {
        __consume(parser, line.total);
        return __fail(
            parser,
            gpa,
            "Missing expected LF after header value",
            "HPE_LF_EXPECTED",
        );
    }
    if (!is_trailer) {
        if (__note_header(parser, name, value)) |failure| {
            __consume(parser, line.total);
            return __fail(parser, gpa, failure.reason, failure.code);
        }
    }
    __consume(parser, line.total);
    _ = try __collect_pair(parser, gpa, is_trailer, name, value);
    return null;
}

//
// Reads a piece of a content-length body from the buffered bytes, copying
// at most the declared length, and queues message_complete behind the last
// piece. Returns the none event when no body byte is buffered, and the end
// of file failure when the connection closed inside the body.
//
pub fn __read_body_piece(parser: *Parser, gpa: Allocator) Allocator.Error!?Event {
    assert(parser.state == .body_content_length);
    assert(parser.max_header_size > 0);
    const available = parser.leftover();
    if (available.len == 0) {
        if (parser.finished) {
            return __fail_eof(parser, gpa);
        }
        return .none;
    }
    var take: u64 = available.len;
    if (take > parser.body_remaining) {
        take = parser.body_remaining;
    }
    assert(take > 0);
    const piece = try gpa.dupe(u8, available[0..@intCast(take)]);
    __consume(parser, take);
    parser.body_remaining -= take;
    if (parser.body_remaining == 0) {
        parser.complete_pending = true;
    }
    assert(piece.len == take);
    return .{
        .body = piece,
    };
}

//
// Reads a piece of a response body that ends at connection close from the
// buffered bytes. When the connection has closed and every buffered byte
// has been delivered, message_complete is queued. Returns the none event
// when no body byte is buffered and the connection is still open.
//
pub fn __read_close_body_piece(parser: *Parser, gpa: Allocator) Allocator.Error!?Event {
    assert(parser.state == .body_until_close);
    assert(parser.max_header_size > 0);
    const available = parser.leftover();
    if (available.len == 0) {
        if (parser.finished) {
            parser.complete_pending = true;
            return null;
        }
        return .none;
    }
    const piece = try gpa.dupe(u8, available);
    __consume(parser, available.len);
    assert(piece.len == available.len);
    return .{
        .body = piece,
    };
}

//
// Reads one chunk size line when a complete line is buffered, following
// llhttp: hexadecimal digits, then an optional extension list after a
// semicolon with no spaces in strict mode. A size of zero moves the parser
// to reading trailers. Returns an event when reading must wait or fails,
// and null when the size read cleanly.
//
pub fn __read_chunk_size(parser: *Parser, gpa: Allocator) Allocator.Error!?Event {
    assert(parser.state == .body_chunk_size);
    assert(parser.max_header_size > 0);
    const line = __peek_line(parser) orelse {
        if (parser.leftover().len > parser.max_header_size) {
            return __fail(
                parser,
                gpa,
                "Invalid character in chunk size",
                "HPE_INVALID_CHUNK_SIZE",
            );
        }
        if (parser.finished) {
            return __fail_eof(parser, gpa);
        }
        return .none;
    };
    var index: u64 = 0;
    var size: u64 = 0;
    while (index < line.text.len) {
        const digit = hex_digit_value(line.text[@intCast(index)]) orelse {
            break;
        };
        const digit_value: u64 = digit;
        if (size > (std.math.maxInt(u64) - digit_value) / 16) {
            __consume(parser, line.total);
            return __fail(
                parser,
                gpa,
                "Invalid character in chunk size",
                "HPE_INVALID_CHUNK_SIZE",
            );
        }
        size = size * 16 + digit_value;
        index += 1;
    }
    if (index == 0) {
        __consume(parser, line.total);
        return __fail(
            parser,
            gpa,
            "Invalid character in chunk size",
            "HPE_INVALID_CHUNK_SIZE",
        );
    }
    if (index < line.text.len) {
        if (line.text[@intCast(index)] != ';') {
            __consume(parser, line.total);
            return __fail(
                parser,
                gpa,
                "Invalid character in chunk size",
                "HPE_INVALID_CHUNK_SIZE",
            );
        }
        const extension = line.text[@intCast(index + 1)..];
        if (!is_valid_chunk_extension(extension)) {
            __consume(parser, line.total);
            return __fail(
                parser,
                gpa,
                "Invalid character in chunk extensions",
                "HPE_STRICT",
            );
        }
    }
    __consume(parser, line.total);
    if (line.bare_lf and !parser.lenient) {
        return __fail(parser, gpa, "Missing expected LF after chunk size", "HPE_LF_EXPECTED");
    }
    if (size == 0) {
        parser.head_bytes = 0;
        parser.state = .trailers;
        assert(parser.state == .trailers);
        return null;
    }
    parser.chunk_remaining = size;
    parser.state = .body_chunk_data;
    assert(parser.chunk_remaining > 0);
    return null;
}

//
// Reads a piece of chunk data from the buffered bytes, copying at most the
// rest of the chunk, and moves to reading the CRLF after the data when the
// chunk is complete. Returns the none event when no data byte is buffered,
// and the end of file failure when the connection closed inside the chunk.
//
pub fn __read_chunk_piece(parser: *Parser, gpa: Allocator) Allocator.Error!?Event {
    assert(parser.state == .body_chunk_data);
    assert(parser.chunk_remaining > 0);
    const available = parser.leftover();
    if (available.len == 0) {
        if (parser.finished) {
            return __fail_eof(parser, gpa);
        }
        return .none;
    }
    var take: u64 = available.len;
    if (take > parser.chunk_remaining) {
        take = parser.chunk_remaining;
    }
    assert(take > 0);
    const piece = try gpa.dupe(u8, available[0..@intCast(take)]);
    __consume(parser, take);
    parser.chunk_remaining -= take;
    if (parser.chunk_remaining == 0) {
        parser.state = .body_chunk_data_crlf;
    }
    assert(piece.len == take);
    return .{
        .body = piece,
    };
}

//
// Reads the CRLF that follows chunk data, waiting when only the carriage
// return has arrived. Any other byte earns the llhttp Expected LF after
// chunk data failure. Lenient mode also accepts a bare line feed.
//
pub fn __read_chunk_crlf(parser: *Parser, gpa: Allocator) Allocator.Error!?Event {
    assert(parser.state == .body_chunk_data_crlf);
    assert(parser.max_header_size > 0);
    const available = parser.leftover();
    if (available.len == 0) {
        if (parser.finished) {
            return __fail_eof(parser, gpa);
        }
        return .none;
    }
    if (parser.lenient and available[0] == '\n') {
        __consume(parser, 1);
        parser.state = .body_chunk_size;
        return null;
    }
    if (available[0] != '\r') {
        return __fail(parser, gpa, "Expected LF after chunk data", "HPE_STRICT");
    }
    if (available.len < 2) {
        if (parser.finished) {
            return __fail_eof(parser, gpa);
        }
        return .none;
    }
    if (available[1] != '\n') {
        return __fail(parser, gpa, "Expected LF after chunk data", "HPE_STRICT");
    }
    __consume(parser, 2);
    parser.state = .body_chunk_size;
    assert(parser.state == .body_chunk_size);
    return null;
}

test {
    _ = @import("node-http-core.test.zig");
}
