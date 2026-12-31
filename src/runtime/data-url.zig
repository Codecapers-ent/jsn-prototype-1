//
// The parts of node's module loader that read a `data:` URL, from node v26.15.0: the format its
// MIME type gives (getDataProtocolModuleFormat and mimeToFormat in
// lib/internal/modules/esm/get_format.js) and the bytes it holds (dataURLProcessor in
// lib/internal/data_url.js). It has no runtime state, because the compiler uses it too, through
// url-syntax.zig, to compile the modules `data:` specifiers name. docs/module-formats.md explains
// where each is used.
//
// The departure from node: dataURLProcessor also parses the MIME type, which the loader does not
// read, so that is left out.
//

const std = @import("std");

const Allocator = std.mem.Allocator;

//
// What the loader makes of a data: URL's module.
//
pub const Format = enum {
    module,
    json,
    wasm,

    //
    // A MIME type the loader has no format for.
    //
    unknown,
};

//
// Returns whether the module path `path` is a data: URL, which the module has in place of a file.
//
pub fn is_data_url(path: []const u8) bool {
    return std.mem.startsWith(u8, path, "data:");
}

//
// Returns the MIME type at the start of the data: URL `href`, or null when it does not start with
// one: what /^([^/]+\/[^;,]+)(?:;[^,]*)?,/ matches first in its pathname.
//
pub fn mime_of(href: []const u8) ?[]const u8 {
    const rest = href["data:".len..];
    const pathname = rest[0 .. std.mem.indexOfAny(u8, rest, "?#") orelse rest.len];
    const slash = std.mem.indexOfScalar(u8, pathname, '/') orelse return null;
    const end = std.mem.indexOfAnyPos(u8, pathname, slash + 1, ";,") orelse return null;
    if (slash == 0 or end == slash + 1 or std.mem.indexOfScalarPos(u8, pathname, end, ',') == null) {
        return null;
    }
    return pathname[0..end];
}

//
// getDataProtocolModuleFormat: the format of the module the data: URL `href` holds.
//
pub fn format_of(href: []const u8) Format {
    const mime = mime_of(href) orelse return .unknown;
    // /^\s*(text|application)\/javascript\s*(;\s*charset=utf-?8\s*)?$/i, where no `;` is in `mime`.
    const trimmed = std.mem.trim(u8, mime, " \t\n\r\x0B\x0C");
    if (std.ascii.eqlIgnoreCase(trimmed, "text/javascript") or std.ascii.eqlIgnoreCase(trimmed, "application/javascript")) {
        return .module;
    }
    if (std.mem.eql(u8, mime, "application/json")) {
        return .json;
    }
    if (std.mem.eql(u8, mime, "application/wasm")) {
        return .wasm;
    }
    return .unknown;
}

//
// dataURLProcessor: the bytes the data: URL `href` holds, which the caller owns, or null when it
// has no `,` or its base64 is not valid.
//
pub fn body_of(gpa: Allocator, href: []const u8) Allocator.Error!?[]u8 {
    const input = href["data:".len .. std.mem.indexOfScalar(u8, href, '#') orelse href.len];
    const comma = std.mem.indexOfScalar(u8, input, ',') orelse return null;
    const mime_type = std.mem.trim(u8, input[0..comma], "\r\n\t\x0C ");
    const body = try percent_decode(gpa, input[comma + 1 ..]);
    if (!is_base64(mime_type)) {
        return body;
    }
    defer gpa.free(body);
    return forgiving_base64(gpa, body);
}

//
// Returns whether /;(\u0020){0,}base64$/i matches `mime_type`.
//
pub fn is_base64(mime_type: []const u8) bool {
    const word = "base64";
    if (!std.ascii.endsWithIgnoreCase(mime_type, word)) {
        return false;
    }
    const before = std.mem.trimEnd(u8, mime_type[0 .. mime_type.len - word.len], " ");
    return std.mem.endsWith(u8, before, ";");
}

//
// percentDecode: the bytes of `input` with each `%` and two hexadecimal digits as the byte they
// stand for. The caller owns the result.
//
pub fn percent_decode(gpa: Allocator, input: []const u8) Allocator.Error![]u8 {
    var output: std.ArrayList(u8) = try .initCapacity(gpa, input.len);
    errdefer output.deinit(gpa);
    var index: usize = 0;
    while (index < input.len) : (index += 1) {
        if (input[index] == '%' and index + 2 < input.len) {
            if (std.fmt.parseInt(u8, input[index + 1 .. index + 3], 16) catch null) |byte| {
                if (std.ascii.isHex(input[index + 1])) {
                    output.appendAssumeCapacity(byte);
                    index += 2;
                    continue;
                }
            }
        }
        output.appendAssumeCapacity(input[index]);
    }
    return output.toOwnedSlice(gpa);
}

//
// forgivingBase64: the bytes the base64 text `data` stands for, which the caller owns, or null when
// it is not valid.
//
pub fn forgiving_base64(gpa: Allocator, data: []const u8) Allocator.Error!?[]u8 {
    var text: std.ArrayList(u8) = try .initCapacity(gpa, data.len);
    defer text.deinit(gpa);
    for (data) |byte| {
        if (std.mem.indexOfScalar(u8, "\t\n\x0C\r ", byte) == null) {
            text.appendAssumeCapacity(byte);
        }
    }
    var length = text.items.len;
    if (length % 4 == 0 and length > 0 and text.items[length - 1] == '=') {
        length -= 1;
        if (text.items[length - 1] == '=') {
            length -= 1;
        }
    }
    if (length % 4 == 1) {
        return null;
    }
    const decoder = std.base64.standard_no_pad.Decoder;
    // Buffer.from ignores the bits past the last whole byte, which Zig's decoder refuses.
    var bits: u32 = 0;
    var bit_count: u5 = 0;
    var output: std.ArrayList(u8) = try .initCapacity(gpa, length);
    errdefer output.deinit(gpa);
    for (text.items[0..length]) |byte| {
        const value = decoder.char_to_index[byte];
        if (value == 0xff) {
            output.deinit(gpa);
            return null;
        }
        bits = bits << 6 | value;
        bit_count += 6;
        if (bit_count >= 8) {
            bit_count -= 8;
            output.appendAssumeCapacity(@truncate(bits >> bit_count));
        }
    }
    return try output.toOwnedSlice(gpa);
}

//
// Returns the extension of the file at `path` when node's loader knows no format for it, which
// getFileProtocolModuleFormat throws ERR_UNKNOWN_FILE_EXTENSION for, or null (get_format.js in
// lib/internal/modules/esm). `.jsx` and `.tsx`, which
// jsn compiles and node does not load, count as known.
//
pub fn unknown_extension(path: []const u8) ?[]const u8 {
    const last = std.mem.lastIndexOfAny(u8, path, "/\\.") orelse return null;
    if (path[last] != '.' or last == 0 or path[last - 1] == '/' or path[last - 1] == '\\') {
        return null;
    }
    const extension = path[last..];
    for ([_][]const u8{ ".js", ".mjs", ".cjs", ".json", ".wasm", ".node", ".ts", ".mts", ".cts", ".jsx", ".tsx" }) |known| {
        if (std.mem.eql(u8, extension, known)) {
            return null;
        }
    }
    return extension;
}

test {
    _ = @import("data-url.test.zig");
}
