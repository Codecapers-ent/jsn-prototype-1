//
// undici's lib/web/fetch/formdata-parser.js, as node v26.15.0 bundles it: the
// multipart/form-data parser Body.formData() runs. It reads the body's bytes in place, as
// undici reads its Buffer, and gives an entry list of { name, value } with makeEntry's
// entries, each error a TypeError "Failed to parse body as FormData." whose cause names
// the problem, as undici's parsingError makes it. docs/fetch.md explains where it is used.
//

const std = @import("std");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const node_fetch_data_url = @import("node-fetch-data-url.zig");
const node_fetch_formdata = @import("node-fetch-formdata.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const typed_array_object = @import("../typed-array-object.zig");
const buffer_module = @import("../typed-array-buffer.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const undefined_value = value_module.undefined_value;
const null_value = value_module.null_value;

//
// The bytes a Uint8Array views.
//
pub fn bytes_of(view: Value) []const u8 {
    const record = typed_array_object.typed_array_of(view);
    const all = buffer_module.bytes_of(buffer_module.buffer_of(record.buffer));
    return all[record.byte_offset..][0..record.array_length];
}

//
// parsingError: a TypeError with a TypeError of the cause as its cause.
//
pub fn throw_parsing_error(rt: *Runtime, cause: []const u8) Thrown {
    const type_error = try node_shared.read_global(rt, "TypeError");
    const inner = errors.create_error(rt, .type_error, cause);
    const options = object.create_plain_object(rt);
    try node_shared.set_property(rt, options, "cause", inner);
    const made = try function.construct(rt, type_error, &.{ node_shared.text_value(rt, "Failed to parse body as FormData."), options }, type_error);
    return runtime_state.throw_value(rt, made);
}

//
// isCTL, isTSpecial and isToken.
//
pub fn is_ctl(char: u8) bool {
    return char <= 0x1f or char == 0x7f;
}

pub fn is_tspecial(char: u8) bool {
    return switch (char) {
        0x28, 0x29, 0x3c, 0x3e, 0x40, 0x2c, 0x3b, 0x3a, 0x5c, 0x22, 0x2f, 0x5b, 0x5d, 0x3f, 0x3d => true,
        else => false,
    };
}

pub fn is_token(char: u8) bool {
    return char <= 0x7f and char != 0x20 and char != 0x09 and !is_ctl(char) and !is_tspecial(char);
}

//
// collectASequenceOfBytes, with the condition as a Zig function.
//
pub fn collect(input: []const u8, position: *usize, condition: *const fn (u8) bool) []const u8 {
    var end = position.*;
    while (end < input.len and condition(input[end])) end += 1;
    const start = position.*;
    position.* = end;
    return input[start..end];
}

//
// removeChars on bytes. undici stops trimming the trail at index 1, so a lone matching
// first byte stays, as here.
//
pub fn remove_chars(input: []const u8, leading: bool, trailing: bool, predicate: *const fn (u8) bool) []const u8 {
    if (input.len == 0) return input;
    var lead: usize = 0;
    var trail: isize = @as(isize, @intCast(input.len)) - 1;
    if (leading) {
        while (lead < input.len and predicate(input[lead])) lead += 1;
    }
    if (trailing) {
        while (trail > 0 and predicate(input[@intCast(trail)])) trail -= 1;
    }
    if (lead == 0 and trail == @as(isize, @intCast(input.len)) - 1) return input;
    const end: isize = trail + 1;
    if (end <= @as(isize, @intCast(lead))) return input[lead..lead];
    return input[lead..@intCast(end)];
}

fn is_space_or_tab(char: u8) bool {
    return char == 0x20 or char == 0x09;
}

fn not_line_end(char: u8) bool {
    return char != 0x0a and char != 0x0d;
}

fn header_name_char(char: u8) bool {
    return char != 0x0a and char != 0x0d and char != 0x3a;
}

fn attribute_name_char(char: u8) bool {
    return is_token(char) and char != 0x3d and char != 0x2a;
}

fn extended_value_char(char: u8) bool {
    return char != 0x20 and char != 0x0d and char != 0x0a and char != 0x3b;
}

fn quoted_value_char(char: u8) bool {
    return char != 0x0a and char != 0x0d and char != 0x22;
}

fn token_value_char(char: u8) bool {
    return is_token(char) and char != 0x3b;
}

fn token_char(char: u8) bool {
    return is_token(char);
}

//
// The byte at a position, or null past the end, as undici's undefined.
//
fn at(input: []const u8, index: usize) ?u8 {
    return if (index < input.len) input[index] else null;
}

//
// The index of a needle at or after a position, as Buffer.prototype.indexOf.
//
fn index_of(input: []const u8, needle: []const u8, from: usize) ?usize {
    if (from > input.len) return null;
    const found = std.mem.indexOfPos(u8, input, from, needle) orelse return null;
    return found;
}

//
// Decodes bytes as UTF-8 with the decoder kept in the state under the name.
//
fn decode(rt: *Runtime, state: Value, decoder_name: []const u8, bytes: []const u8) Thrown!Value {
    const buffer = try node_shared.state_get(rt, state, "Buffer");
    const copy = try node_shared.call_method(rt, buffer, "from", &.{try latin1_string(rt, bytes), node_shared.text_value(rt, "latin1")});
    return node_shared.call_method(rt, try node_shared.state_get(rt, state, decoder_name), "decode", &.{copy});
}

//
// isomorphicDecode: each byte as the code unit of the same value.
//
fn latin1_string(rt: *Runtime, bytes: []const u8) Thrown!Value {
    return string.string_from_latin1(rt, bytes);
}

//
// The parsed headers of one part.
//
const Headers = struct {
    name: Value = null_value,
    filename: Value = null_value,
    content_type: Value = null_value,
    encoding: Value = null_value,
};

//
// parseContentDispositionAttribute: one attribute, or null when none can be read.
//
fn parse_attribute(rt: *Runtime, state: Value, input: []const u8, position: *usize) Thrown!?struct { name: []const u8, value: Value, extended: bool } {
    if (at(input, position.*) == 0x3b) position.* += 1;
    _ = collect(input, position, is_space_or_tab);
    const attribute_name = collect(input, position, attribute_name_char);
    if (attribute_name.len == 0) return null;
    const extended = at(input, position.*) == 0x2a;
    if (extended) position.* += 1;
    if (at(input, position.*) != 0x3d) return null;
    position.* += 1;
    _ = collect(input, position, is_space_or_tab);
    var value: Value = undefined;
    if (extended) {
        const header_value = collect(input, position, extended_value_char);
        const charset_separator = std.mem.indexOfScalar(u8, header_value, 0x27);
        const language_separator = if (charset_separator) |first| std.mem.indexOfScalarPos(u8, header_value, first + 1, 0x27) else null;
        if (charset_separator == null or language_separator == null) {
            return throw_parsing_error(rt, "expected charset and language separators in extended value");
        }
        if (charset_separator.? != 5 or
            (header_value[0] != 0x75 and header_value[0] != 0x55) or
            (header_value[1] != 0x74 and header_value[1] != 0x54) or
            (header_value[2] != 0x66 and header_value[2] != 0x46) or
            header_value[3] != 0x2d or header_value[4] != 0x38)
        {
            return throw_parsing_error(rt, "unknown charset, expected utf-8");
        }
        const decoded = try decode(rt, state, "textDecoder", header_value[language_separator.? + 1 ..]);
        const decode_uri = try node_shared.read_global(rt, "decodeURIComponent");
        value = try function.call(rt, decode_uri, undefined_value, &.{decoded});
    } else if (at(input, position.*) == 0x22) {
        position.* += 1;
        const quoted = collect(input, position, quoted_value_char);
        if (at(input, position.*) != 0x22) {
            return throw_parsing_error(rt, "Closing quote not found");
        }
        position.* += 1;
        const decoded = try decode(rt, state, "textDecoder", quoted);
        value = try unescape_quoted(rt, decoded);
    } else {
        const token = collect(input, position, token_value_char);
        value = try decode(rt, state, "textDecoder", token);
    }
    return .{ .name = attribute_name, .value = value, .extended = extended };
}

//
// .replace(/%0A/ig, '\n').replace(/%0D/ig, '\r').replace(/%22/g, '"').
//
fn unescape_quoted(rt: *Runtime, decoded: Value) Thrown!Value {
    const gpa = runtime_state.system_allocator(rt);
    const units = node_fetch_data_url.units_copy(rt, decoded);
    defer gpa.free(units);
    var first: node_fetch_data_url.Units = .empty;
    defer first.deinit(gpa);
    try replace_escape(rt, units, &first, 'A', '\n', true);
    var second: node_fetch_data_url.Units = .empty;
    defer second.deinit(gpa);
    try replace_escape(rt, first.items, &second, 'D', '\r', true);
    var third: node_fetch_data_url.Units = .empty;
    defer third.deinit(gpa);
    try replace_escape(rt, second.items, &third, '2', '"', false);
    return node_fetch_data_url.string_of(rt, third.items);
}

//
// Replaces %0X (or %22 when digit is '2') with the unit, X matched in either case when
// ignore_case is set.
//
fn replace_escape(rt: *Runtime, input: []const u16, out: *node_fetch_data_url.Units, letter: u8, replacement: u16, ignore_case: bool) Thrown!void {
    var index: usize = 0;
    while (index < input.len) {
        if (index + 2 < input.len and input[index] == '%') {
            const first_digit: u16 = if (letter == '2') '2' else '0';
            const lower: u16 = if (letter >= 'A' and letter <= 'Z') letter + 32 else letter;
            const second_matches = input[index + 2] == letter or (ignore_case and input[index + 2] == lower);
            if (input[index + 1] == first_digit and second_matches) {
                node_fetch_data_url.push_unit(rt, out, replacement);
                index += 3;
                continue;
            }
        }
        node_fetch_data_url.push_unit(rt, out, input[index]);
        index += 1;
    }
}

//
// The lowercase ASCII of bytes, compared with a name.
//
fn lower_equals(bytes: []const u8, name: []const u8) bool {
    return std.ascii.eqlIgnoreCase(bytes, name);
}

//
// parseMultipartFormDataHeaders.
//
fn parse_headers(rt: *Runtime, state: Value, input: []const u8, position: *usize) Thrown!Headers {
    var result: Headers = .{};
    while (true) {
        if (at(input, position.*) == 0x0d and at(input, position.* + 1) == 0x0a) {
            if (result.name == null_value) {
                return throw_parsing_error(rt, "header name is null");
            }
            return result;
        }
        var header_name = collect(input, position, header_name_char);
        header_name = remove_chars(header_name, true, true, is_space_or_tab);
        if (!is_http_token(header_name)) {
            return throw_parsing_error(rt, "header name does not match the field-name token production");
        }
        if (at(input, position.*) != 0x3a) {
            return throw_parsing_error(rt, "expected :");
        }
        position.* += 1;
        _ = collect(input, position, is_space_or_tab);
        if (lower_equals(header_name, "content-disposition")) {
            result.name = null_value;
            result.filename = null_value;
            var filename_extended = false;
            const disposition = collect(input, position, token_char);
            if (!lower_equals(disposition, "form-data")) {
                return throw_parsing_error(rt, "expected form-data for content-disposition header");
            }
            while (position.* < input.len and (input[position.*] != 0x0d or at(input, position.* + 1) != 0x0a)) {
                const attribute = try parse_attribute(rt, state, input, position) orelse break;
                if (lower_equals(attribute.name, "name")) {
                    result.name = attribute.value;
                } else if (lower_equals(attribute.name, "filename")) {
                    if (attribute.extended) {
                        result.filename = attribute.value;
                        filename_extended = true;
                    } else if (!filename_extended) {
                        result.filename = attribute.value;
                    }
                }
            }
            if (result.name == null_value) {
                return throw_parsing_error(rt, "name attribute is required in content-disposition header");
            }
        } else if (lower_equals(header_name, "content-type")) {
            var header_value = collect(input, position, not_line_end);
            header_value = remove_chars(header_value, false, true, is_space_or_tab);
            result.content_type = try latin1_string(rt, header_value);
        } else if (lower_equals(header_name, "content-transfer-encoding")) {
            var header_value = collect(input, position, not_line_end);
            header_value = remove_chars(header_value, false, true, is_space_or_tab);
            result.encoding = try latin1_string(rt, header_value);
        } else {
            _ = collect(input, position, not_line_end);
        }
        if (at(input, position.*) != 0x0d or at(input, position.* + 1) != 0x0a) {
            return throw_parsing_error(rt, "expected CRLF");
        }
        position.* += 2;
    }
}

//
// HTTP_TOKEN_CODEPOINTS on the header name's text.
//
fn is_http_token(bytes: []const u8) bool {
    if (bytes.len == 0) return false;
    for (bytes) |c| {
        const ok = std.ascii.isAlphanumeric(c) or switch (c) {
            '-', '!', '#', '$', '%', '&', '\'', '*', '+', '.', '^', '_', '`', '|', '~' => true,
            else => false,
        };
        if (!ok) return false;
    }
    return true;
}

//
// multipartFormDataParser(input, mimeType), called with the Buffer of the body's bytes and
// the MIME type record: the entry list.
//
pub fn multipart_form_data_parser(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const gpa = runtime_state.system_allocator(rt);
    const input_view = argument(call, 0);
    const mime_type = argument(call, 1);
    const parameters = try node_shared.property(rt, mime_type, "parameters");
    const boundary_string = try node_shared.call_map(rt, parameters, "get", &.{node_shared.text_value(rt, "boundary")});
    if (boundary_string == undefined_value) {
        return throw_parsing_error(rt, "missing boundary in content-type header");
    }
    const boundary_units = node_fetch_data_url.units_copy(rt, boundary_string);
    defer gpa.free(boundary_units);
    var with_dashes: node_fetch_data_url.Units = .empty;
    defer with_dashes.deinit(gpa);
    node_fetch_data_url.push_ascii(rt, &with_dashes, "--");
    node_fetch_data_url.push(rt, &with_dashes, boundary_units);
    const boundary = node_fetch_data_url.utf8_of_units(rt, with_dashes.items);
    defer gpa.free(boundary);
    const input = bytes_of(input_view);
    const entries = node_shared.make_array(rt);
    var position: usize = index_of(input, boundary, 0) orelse {
        return throw_parsing_error(rt, "no boundary found in multipart body");
    };
    while (true) {
        if (position + boundary.len <= input.len and std.mem.eql(u8, input[position .. position + boundary.len], boundary)) {
            position += boundary.len;
        } else {
            return throw_parsing_error(rt, "expected a value starting with -- and the boundary");
        }
        // bufferStartsWith(input, dd, position) compares input's length with dd's only.
        if (input.len >= 2 and at(input, position) == '-' and at(input, position + 1) == '-') {
            return entries;
        }
        if (at(input, position) != 0x0d or at(input, position + 1) != 0x0a) {
            return throw_parsing_error(rt, "expected CRLF");
        }
        position += 2;
        const headers = try parse_headers(rt, state, input, &position);
        position += 2;
        const boundary_index = index_of(input, boundary[2..], position) orelse {
            return throw_parsing_error(rt, "expected boundary after body");
        };
        const body_end: usize = if (boundary_index >= 4) boundary_index - 4 else 0;
        const body_slice = if (body_end > position) input[position..body_end] else input[position..position];
        position += body_slice.len;
        const buffer_class = try node_shared.state_get(rt, state, "Buffer");
        var body = try node_shared.call_method(rt, buffer_class, "from", &.{ try latin1_string(rt, body_slice), node_shared.text_value(rt, "latin1") });
        if (headers.encoding != null_value and string.equals_latin1(rt, headers.encoding, "base64")) {
            const as_text = try node_shared.call_method(rt, body, "toString", &.{});
            body = try node_shared.call_method(rt, buffer_class, "from", &.{ as_text, node_shared.text_value(rt, "base64") });
        }
        if (at(input, position) != 0x0d or at(input, position + 1) != 0x0a) {
            return throw_parsing_error(rt, "expected CRLF");
        }
        position += 2;
        var value: Value = undefined;
        if (headers.filename != null_value) {
            var content_type = headers.content_type;
            if (content_type == null_value) content_type = node_shared.text_value(rt, "text/plain");
            if (!is_ascii_string(rt, content_type)) content_type = node_shared.text_value(rt, "");
            const file_class = try node_shared.state_get(rt, state, "File");
            const parts = node_shared.make_array(rt);
            _ = try node_shared.array_push(rt, parts, body);
            const options = object.create_plain_object(rt);
            try node_shared.set_property(rt, options, "type", content_type);
            value = try function.construct(rt, file_class, &.{ parts, headers.filename, options }, file_class);
        } else {
            value = try node_shared.call_method(rt, try node_shared.state_get(rt, state, "textDecoderIgnoreBOM"), "decode", &.{try node_shared.call_method(rt, buffer_class, "from", &.{body})});
        }
        const entry = try node_fetch_formdata.make_entry(rt, state, headers.name, value, headers.filename);
        _ = try node_shared.array_push(rt, entries, entry);
    }
}

//
// isAsciiString.
//
fn is_ascii_string(rt: *Runtime, text: Value) bool {
    const units = string.units_of(rt, text);
    const length = string.units_length(units);
    var index: usize = 0;
    while (index < length) : (index += 1) {
        if ((string.unit_at(units, index) & ~@as(u16, 0x7f)) != 0) return false;
    }
    return true;
}
