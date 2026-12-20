//
// undici's lib/web/fetch/data-url.js and lib/web/infra/index.js, as node v26.15.0 bundles
// them: the data: URL processor, the MIME type parser and serializer, the HTTP quoted
// string reader and the infra helpers they use (forgiving base64, isomorphic decoding,
// ASCII lowercasing and whitespace removal). Strings are read as their UTF-16 code units,
// as undici's string indexing reads them. A MIME type record is a plain object with
// undici's fields: type, subtype, parameters (a Map) and essence. docs/fetch.md explains
// where each is used.
//

const std = @import("std");
const conversions = @import("../conversions.zig");
const function = @import("../function.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const Allocator = std.mem.Allocator;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const undefined_value = value_module.undefined_value;
const null_value = value_module.null_value;

//
// The code units of a string, copied into memory the caller frees.
//
pub fn units_copy(rt: *Runtime, text: Value) []u16 {
    const units = string.units_of(rt, text);
    const length = string.units_length(units);
    const gpa = runtime_state.system_allocator(rt);
    const copy = gpa.alloc(u16, length) catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    var index: usize = 0;
    while (index < length) : (index += 1) {
        copy[index] = string.unit_at(units, index);
    }
    return copy;
}

//
// A string of the code units.
//
pub fn string_of(rt: *Runtime, units: []const u16) Value {
    return string.string_from_utf16(rt, units);
}

//
// The memory allocator of the runtime.
//
pub fn allocator_of(rt: *Runtime) Allocator {
    return runtime_state.system_allocator(rt);
}

//
// A growing list of code units.
//
pub const Units = std.ArrayList(u16);

pub fn push(rt: *Runtime, list: *Units, units: []const u16) void {
    list.appendSlice(allocator_of(rt), units) catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
}

pub fn push_unit(rt: *Runtime, list: *Units, unit: u16) void {
    list.append(allocator_of(rt), unit) catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
}

pub fn push_ascii(rt: *Runtime, list: *Units, bytes: []const u8) void {
    for (bytes) |byte| push_unit(rt, list, byte);
}

//
// isHTTPWhiteSpace: CR, LF, tab or space.
//
pub fn is_http_whitespace(unit: u16) bool {
    return unit == 0x0d or unit == 0x0a or unit == 0x09 or unit == 0x20;
}

//
// isASCIIWhitespace: tab, LF, form feed, CR or space.
//
pub fn is_ascii_whitespace(unit: u16) bool {
    return unit == 0x09 or unit == 0x0a or unit == 0x0c or unit == 0x0d or unit == 0x20;
}

//
// removeChars: the slice without the leading and trailing units the predicate matches.
//
pub fn remove_chars(input: []const u16, leading: bool, trailing: bool, predicate: *const fn (u16) bool) []const u16 {
    var lead: usize = 0;
    var trail: usize = input.len;
    if (leading) {
        while (lead < input.len and predicate(input[lead])) lead += 1;
    }
    if (trailing) {
        while (trail > lead and predicate(input[trail - 1])) trail -= 1;
    }
    return input[lead..trail];
}

//
// collectASequenceOfCodePointsFast: the units up to the next `char`, moving the position.
//
pub fn collect_until(input: []const u16, char: u16, position: *usize) []const u16 {
    const start = position.*;
    var index = start;
    while (index < input.len and input[index] != char) index += 1;
    position.* = index;
    return input[start..index];
}

//
// HTTP_TOKEN_CODEPOINTS: a non-empty run of token characters.
//
pub fn is_token(input: []const u16) bool {
    if (input.len == 0) return false;
    for (input) |unit| {
        if (unit >= 0x80) return false;
        const c: u8 = @intCast(unit);
        const ok = std.ascii.isAlphanumeric(c) or switch (c) {
            '-', '!', '#', '$', '%', '&', '\'', '*', '+', '.', '^', '_', '`', '|', '~' => true,
            else => false,
        };
        if (!ok) return false;
    }
    return true;
}

//
// HTTP_QUOTED_STRING_TOKENS: a non-empty run of tab, 0x20 to 0x7E and 0x80 to 0xFF.
//
pub fn is_quoted_string_tokens(input: []const u16) bool {
    if (input.len == 0) return false;
    for (input) |unit| {
        if (!(unit == 0x09 or (unit >= 0x20 and unit <= 0x7e) or (unit >= 0x80 and unit <= 0xff))) return false;
    }
    return true;
}

//
// asciiLowercase: A to Z lowered, every other unit kept.
//
pub fn ascii_lowercase(rt: *Runtime, input: []const u16) []u16 {
    const copy = allocator_of(rt).dupe(u16, input) catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    for (copy) |*unit| {
        if (unit.* >= 'A' and unit.* <= 'Z') unit.* += 32;
    }
    return copy;
}

//
// collectAnHTTPQuotedString: reads from the opening quote to the closing one, keeping a
// backslash's next unit; gives the value read when extract is set, or the input slice
// read otherwise.
//
pub fn collect_quoted_string(rt: *Runtime, input: []const u16, position: *usize, extract: bool, out: *Units) void {
    const start = position.*;
    assert(input[position.*] == '"');
    position.* += 1;
    while (true) {
        while (position.* < input.len and input[position.*] != '"' and input[position.*] != '\\') {
            if (extract) push_unit(rt, out, input[position.*]);
            position.* += 1;
        }
        if (position.* >= input.len) break;
        const quote_or_backslash = input[position.*];
        position.* += 1;
        if (quote_or_backslash == '\\') {
            if (position.* >= input.len) {
                if (extract) push_unit(rt, out, '\\');
                break;
            }
            if (extract) push_unit(rt, out, input[position.*]);
            position.* += 1;
        } else {
            assert(quote_or_backslash == '"');
            break;
        }
    }
    if (!extract) {
        push(rt, out, input[start..position.*]);
    }
}

//
// parseMIMEType: a MIME type record, or null for 'failure'.
//
pub fn parse_mime_type(rt: *Runtime, given: []const u16) Thrown!?Value {
    const input = remove_chars(given, true, true, is_http_whitespace);
    var position: usize = 0;
    const kind = collect_until(input, '/', &position);
    if (kind.len == 0 or !is_token(kind)) return null;
    if (position >= input.len) return null;
    position += 1;
    var subtype = collect_until(input, ';', &position);
    subtype = remove_chars(subtype, false, true, is_http_whitespace);
    if (subtype.len == 0 or !is_token(subtype)) return null;
    const gpa = allocator_of(rt);
    const kind_lower = ascii_lowercase(rt, kind);
    defer gpa.free(kind_lower);
    const subtype_lower = ascii_lowercase(rt, subtype);
    defer gpa.free(subtype_lower);
    const record = object.create_plain_object(rt);
    try node_shared.set_property(rt, record, "type", string_of(rt, kind_lower));
    try node_shared.set_property(rt, record, "subtype", string_of(rt, subtype_lower));
    const parameters = try node_shared.make_map(rt);
    try node_shared.set_property(rt, record, "parameters", parameters);
    var essence: Units = .empty;
    defer essence.deinit(gpa);
    push(rt, &essence, kind_lower);
    push_unit(rt, &essence, '/');
    push(rt, &essence, subtype_lower);
    try node_shared.set_property(rt, record, "essence", string_of(rt, essence.items));
    while (position < input.len) {
        position += 1;
        while (position < input.len and is_http_whitespace(input[position])) position += 1;
        const name_start = position;
        while (position < input.len and input[position] != ';' and input[position] != '=') position += 1;
        const name = ascii_lowercase(rt, input[name_start..position]);
        defer gpa.free(name);
        if (position < input.len) {
            if (input[position] == ';') continue;
            position += 1;
        }
        if (position >= input.len) break;
        var value: Units = .empty;
        defer value.deinit(gpa);
        if (input[position] == '"') {
            collect_quoted_string(rt, input, &position, true, &value);
            _ = collect_until(input, ';', &position);
        } else {
            const raw = collect_until(input, ';', &position);
            push(rt, &value, remove_chars(raw, false, true, is_http_whitespace));
            if (value.items.len == 0) continue;
        }
        const name_value = string_of(rt, name);
        if (name.len != 0 and is_token(name) and
            (value.items.len == 0 or is_quoted_string_tokens(value.items)) and
            !conversions.to_boolean(try node_shared.call_map(rt, parameters, "has", &.{name_value})))
        {
            _ = try node_shared.call_map(rt, parameters, "set", &.{ name_value, string_of(rt, value.items) });
        }
    }
    return record;
}

//
// parseMIMEType on a string value.
//
pub fn parse_mime_type_value(rt: *Runtime, input: Value) Thrown!?Value {
    const units = units_copy(rt, input);
    defer allocator_of(rt).free(units);
    return parse_mime_type(rt, units);
}

//
// serializeAMimeType: the essence, then ;name=value for each parameter, quoting a value
// that is not a token and escaping its quotes and backslashes.
//
pub fn serialize_mime_type(rt: *Runtime, record: Value) Thrown!Value {
    const gpa = allocator_of(rt);
    var out: Units = .empty;
    defer out.deinit(gpa);
    const essence = units_copy(rt, try node_shared.property(rt, record, "essence"));
    defer gpa.free(essence);
    push(rt, &out, essence);
    const parameters = try node_shared.property(rt, record, "parameters");
    const array_constructor = try node_shared.read_global(rt, "Array");
    const pairs = try node_shared.call_method(rt, array_constructor, "from", &.{try node_shared.call_map(rt, parameters, "entries", &.{})});
    const count = try node_shared.array_length(rt, pairs);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const pair = try node_shared.array_at(rt, pairs, index);
        const name = units_copy(rt, try node_shared.array_at(rt, pair, 0));
        defer gpa.free(name);
        const value = units_copy(rt, try node_shared.array_at(rt, pair, 1));
        defer gpa.free(value);
        push_unit(rt, &out, ';');
        push(rt, &out, name);
        push_unit(rt, &out, '=');
        if (!is_token(value)) {
            push_unit(rt, &out, '"');
            for (value) |unit| {
                if (unit == '\\' or unit == '"') push_unit(rt, &out, '\\');
                push_unit(rt, &out, unit);
            }
            push_unit(rt, &out, '"');
        } else {
            push(rt, &out, value);
        }
    }
    return string_of(rt, out.items);
}

//
// URLSerializer: the URL's href, without its fragment when excludeFragment is set.
//
pub fn url_serializer(rt: *Runtime, url: Value, exclude_fragment: bool) Thrown!Value {
    const href = try node_shared.property(rt, url, "href");
    if (!exclude_fragment) return href;
    const hash = try node_shared.property(rt, url, "hash");
    const hash_length = string.length_of(hash);
    const href_length = string.length_of(href);
    const serialized = if (hash_length == 0) href else string.substring(rt, href, 0, href_length - hash_length);
    if (hash_length == 0 and href_length > 0) {
        const units = string.units_of(rt, href);
        if (string.unit_at(units, href_length - 1) == '#') {
            return string.substring(rt, serialized, 0, string.length_of(serialized) - 1);
        }
    }
    return serialized;
}

//
// isHexCharByte.
//
pub fn is_hex_byte(byte: u8) bool {
    return (byte >= 0x30 and byte <= 0x39) or (byte >= 0x41 and byte <= 0x46) or (byte >= 0x61 and byte <= 0x66);
}

//
// hexByteToNumber.
//
pub fn hex_value(byte: u8) u8 {
    return if (byte >= 0x30 and byte <= 0x39) byte - 48 else (byte & 0xdf) - 55;
}

//
// percentDecode: %XX with two hex digits becomes the byte, any other byte is kept.
//
pub fn percent_decode(rt: *Runtime, input: []const u8) []u8 {
    const output = allocator_of(rt).alloc(u8, input.len) catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    var j: usize = 0;
    var i: usize = 0;
    while (i < input.len) : (i += 1) {
        const byte = input[i];
        if (byte != 0x25) {
            output[j] = byte;
        } else if (!(i + 2 < input.len and is_hex_byte(input[i + 1]) and is_hex_byte(input[i + 2]))) {
            output[j] = 0x25;
        } else {
            output[j] = (hex_value(input[i + 1]) << 4) | hex_value(input[i + 2]);
            i += 2;
        }
        j += 1;
    }
    return allocator_of(rt).realloc(output, j) catch output[0..j];
}

//
// The UTF-8 encoding of code units, as TextEncoder.encode writes it, with a lone
// surrogate as U+FFFD.
//
pub fn utf8_of_units(rt: *Runtime, units: []const u16) []u8 {
    var out: std.ArrayList(u8) = .empty;
    const gpa = allocator_of(rt);
    var index: usize = 0;
    while (index < units.len) : (index += 1) {
        var code: u21 = units[index];
        if (code >= 0xd800 and code <= 0xdbff and index + 1 < units.len and units[index + 1] >= 0xdc00 and units[index + 1] <= 0xdfff) {
            code = 0x10000 + ((code - 0xd800) << 10) + (units[index + 1] - 0xdc00);
            index += 1;
        } else if (code >= 0xd800 and code <= 0xdfff) {
            code = 0xfffd;
        }
        var buffer: [4]u8 = undefined;
        const length = std.unicode.utf8Encode(code, &buffer) catch unreachable;
        out.appendSlice(gpa, buffer[0..length]) catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    }
    return out.toOwnedSlice(gpa) catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
}

//
// forgivingBase64: the decoded bytes, or null for 'failure'.
//
pub fn forgiving_base64(rt: *Runtime, input: []const u16) ?[]u8 {
    const gpa = allocator_of(rt);
    var data: std.ArrayList(u8) = .empty;
    defer data.deinit(gpa);
    for (input) |unit| {
        if (unit == 0x09 or unit == 0x0a or unit == 0x0c or unit == 0x0d or unit == 0x20) continue;
        if (unit > 0x7f) return null;
        data.append(gpa, @intCast(unit)) catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    }
    var length = data.items.len;
    if (length % 4 == 0 and length > 0) {
        if (data.items[length - 1] == '=') {
            length -= 1;
            if (length > 0 and data.items[length - 1] == '=') length -= 1;
        }
    }
    if (length % 4 == 1) return null;
    for (data.items[0..length]) |byte| {
        if (!(std.ascii.isAlphanumeric(byte) or byte == '+' or byte == '/')) return null;
    }
    const decoder = std.base64.standard_no_pad.Decoder;
    const size = decoder.calcSizeForSlice(data.items[0..length]) catch return null;
    const out = gpa.alloc(u8, size) catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    decoder.decode(out, data.items[0..length]) catch {
        gpa.free(out);
        return null;
    };
    return out;
}

//
// The result of dataURLProcessor: the MIME type record and the body's bytes.
//
pub const DataUrl = struct { mime_type: Value, body: []u8 };

//
// dataURLProcessor: the MIME type and body of a data: URL, or null for 'failure'.
//
pub fn data_url_processor(rt: *Runtime, url: Value) Thrown!?DataUrl {
    const gpa = allocator_of(rt);
    const serialized = units_copy(rt, try url_serializer(rt, url, true));
    defer gpa.free(serialized);
    const input = serialized[5..];
    var position: usize = 0;
    const mime_raw = collect_until(input, ',', &position);
    const mime_length = mime_raw.len;
    var mime_type = remove_chars(mime_raw, true, true, is_ascii_whitespace);
    if (position >= input.len) return null;
    position += 1;
    const encoded = utf8_of_units(rt, input[mime_length + 1 ..]);
    defer gpa.free(encoded);
    var body = percent_decode(rt, encoded);
    if (ends_with_base64(mime_type)) {
        const as_string = gpa.alloc(u16, body.len) catch runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
        defer gpa.free(as_string);
        for (body, 0..) |byte, index| as_string[index] = byte;
        const decoded = forgiving_base64(rt, as_string) orelse {
            gpa.free(body);
            return null;
        };
        gpa.free(body);
        body = decoded;
        mime_type = mime_type[0 .. mime_type.len - 6];
        while (mime_type.len > 0 and mime_type[mime_type.len - 1] == ' ') mime_type = mime_type[0 .. mime_type.len - 1];
        mime_type = mime_type[0 .. mime_type.len - 1];
    }
    var full: Units = .empty;
    defer full.deinit(gpa);
    if (mime_type.len > 0 and mime_type[0] == ';') {
        push_ascii(rt, &full, "text/plain");
    }
    push(rt, &full, mime_type);
    var record = try parse_mime_type(rt, full.items);
    if (record == null) {
        var fallback: Units = .empty;
        defer fallback.deinit(gpa);
        push_ascii(rt, &fallback, "text/plain;charset=US-ASCII");
        record = try parse_mime_type(rt, fallback.items);
    }
    return .{ .mime_type = record.?, .body = body };
}

//
// /;\u0020*[Bb][Aa][Ss][Ee]64$/: a semicolon, spaces, then "base64" in any case at the end.
//
pub fn ends_with_base64(input: []const u16) bool {
    if (input.len < 7) return false;
    const word = "base64";
    var index: usize = 0;
    while (index < 6) : (index += 1) {
        var unit = input[input.len - 6 + index];
        if (unit >= 'A' and unit <= 'Z') unit += 32;
        if (unit != word[index]) return false;
    }
    var rest = input.len - 6;
    while (rest > 0 and input[rest - 1] == ' ') rest -= 1;
    return rest > 0 and input[rest - 1] == ';';
}

//
// gettingDecodingSplitting: splits a header value on commas outside quoted strings,
// removing the tabs and spaces around each part.
//
pub fn getting_decoding_splitting(rt: *Runtime, value: Value) Thrown!Value {
    const gpa = allocator_of(rt);
    const input = units_copy(rt, value);
    defer gpa.free(input);
    var position: usize = 0;
    const values = node_shared.make_array(rt);
    var temporary: Units = .empty;
    defer temporary.deinit(gpa);
    while (position < input.len) {
        while (position < input.len and input[position] != '"' and input[position] != ',') {
            push_unit(rt, &temporary, input[position]);
            position += 1;
        }
        if (position < input.len) {
            if (input[position] == 0x22) {
                collect_quoted_string(rt, input, &position, false, &temporary);
                if (position < input.len) continue;
            } else {
                assert(input[position] == 0x2c);
                position += 1;
            }
        }
        const trimmed = remove_chars(temporary.items, true, true, is_tab_or_space);
        _ = try node_shared.array_push(rt, values, string_of(rt, trimmed));
        temporary.clearRetainingCapacity();
    }
    return values;
}

fn is_tab_or_space(unit: u16) bool {
    return unit == 0x9 or unit == 0x20;
}

//
// extractMimeType: the last parseable Content-Type of the list, carrying an earlier
// charset over to one of the same essence that lacks it, or null for 'failure'.
//
pub fn extract_mime_type(rt: *Runtime, list_get: Value) Thrown!?Value {
    if (list_get == null_value) return null;
    const values = try getting_decoding_splitting(rt, list_get);
    var charset = null_value;
    var essence = null_value;
    var mime_type: ?Value = null;
    const count = try node_shared.array_length(rt, values);
    var index: u64 = 0;
    while (index < count) : (index += 1) {
        const temporary = try parse_mime_type_value(rt, try node_shared.array_at(rt, values, index)) orelse continue;
        const temporary_essence = try node_shared.property(rt, temporary, "essence");
        if (string.equals_latin1(rt, temporary_essence, "*/*")) continue;
        mime_type = temporary;
        const parameters = try node_shared.property(rt, temporary, "parameters");
        const charset_key = node_shared.text_value(rt, "charset");
        const has_charset = conversions.to_boolean(try node_shared.call_map(rt, parameters, "has", &.{charset_key}));
        if (essence == null_value or !string.equals(rt, temporary_essence, essence)) {
            charset = null_value;
            if (has_charset) {
                charset = try node_shared.call_map(rt, parameters, "get", &.{charset_key});
            }
            essence = temporary_essence;
        } else if (!has_charset and charset != null_value) {
            _ = try node_shared.call_map(rt, parameters, "set", &.{ charset_key, charset });
        }
    }
    return mime_type;
}

test {
    _ = @import("node-fetch-data-url.test.zig");
}
