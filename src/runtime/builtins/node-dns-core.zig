//
// Provides the pure DNS wire-format core the node:dns module is built on:
// building one-question queries, parsing responses with compressed names,
// decoding the record data of the record types node:dns returns, strict
// IPv4 and IPv6 address text parsing and formatting, reverse lookup names,
// and reading nameserver lines from resolv.conf text and address lines from
// hosts file text. The file imports only the Zig standard library and no
// part of the jsn runtime, so it compiles into the freestanding runtime
// image: it uses no threads, no file system, no sockets and no allocation.
// Every result lands in a caller-provided fixed buffer or in a fixed-size
// struct returned by value, so the node:dns layer owns all storage and all
// input and output, and this file only converts between bytes and values.
//
const std = @import("std");

const assert = std.debug.assert;

//
// The size in bytes of a DNS message header: identifier, flags, and the
// four section counts, two bytes each, as RFC 1035 section 4.1.1 defines.
//
pub const header_size: u32 = 12;

//
// The largest wire-format name in bytes, counting one length byte per label
// and the final zero byte, as RFC 1035 section 2.3.4 limits names to 255
// octets. Decoded dotted text therefore fits in 254 bytes with room for
// the root name written as one dot.
//
pub const max_name_wire_length: u32 = 255;

//
// The largest label in bytes, as RFC 1035 section 2.3.4 limits labels to
// 63 octets, which is also the largest value the low six bits of a label
// length byte hold before the top two bits mark a compression pointer.
//
pub const max_label_length: u32 = 63;

//
// The record class for Internet addresses, the only class node:dns queries
// ask for and the class its answers carry outside the OPT pseudo-record.
//
pub const class_in: u16 = 1;

//
// Names the record types node:dns asks for and decodes, with the numeric
// values the DNS registries assign them. The type is open, marked by the
// trailing underscore field, because a response may carry a type this file
// does not decode and the parser must still report its numeric value. The
// upper-case constants repeat the values as plain u16 numbers for callers
// that store a query type without the enum.
//
pub const RecordType = enum(u16) {
    a = 1,
    ns = 2,
    cname = 5,
    soa = 6,
    ptr = 12,
    mx = 15,
    txt = 16,
    aaaa = 28,
    srv = 33,
    naptr = 35,
    opt = 41,
    tlsa = 52,
    caa = 257,
    any = 255,
    _,

    //
    // The numeric value of the A record type, for callers holding a u16.
    //
    pub const A: u16 = 1;

    //
    // The numeric value of the NS record type, for callers holding a u16.
    //
    pub const NS: u16 = 2;

    //
    // The numeric value of the CNAME record type, for callers holding a u16.
    //
    pub const CNAME: u16 = 5;

    //
    // The numeric value of the SOA record type, for callers holding a u16.
    //
    pub const SOA: u16 = 6;

    //
    // The numeric value of the PTR record type, for callers holding a u16.
    //
    pub const PTR: u16 = 12;

    //
    // The numeric value of the MX record type, for callers holding a u16.
    //
    pub const MX: u16 = 15;

    //
    // The numeric value of the TXT record type, for callers holding a u16.
    //
    pub const TXT: u16 = 16;

    //
    // The numeric value of the AAAA record type, for callers holding a u16.
    //
    pub const AAAA: u16 = 28;

    //
    // The numeric value of the SRV record type, for callers holding a u16.
    //
    pub const SRV: u16 = 33;

    //
    // The numeric value of the NAPTR record type, for callers holding a u16.
    //
    pub const NAPTR: u16 = 35;

    //
    // The numeric value of the OPT record type, for callers holding a u16.
    //
    pub const OPT: u16 = 41;

    //
    // The numeric value of the TLSA record type, for callers holding a u16.
    //
    pub const TLSA: u16 = 52;

    //
    // The numeric value of the CAA record type, for callers holding a u16.
    //
    pub const CAA: u16 = 257;

    //
    // The numeric value of the ANY query type, for callers holding a u16.
    //
    pub const ANY: u16 = 255;
};

//
// The response code for a query the server answered without an error, the
// value the node:dns layer treats as success before it reads any record.
//
pub const rcode_no_error: u16 = 0;

//
// The response code for a query whose name does not exist, which the
// node:dns layer maps onto its ENOTFOUND error.
//
pub const rcode_name_error: u16 = 3;

//
// Reads a two-byte big-endian integer at offset in bytes, for the header
// fields, counts and record fields the wire format stores that way. The
// caller checks the offset is in range before calling.
//
pub fn read_u16(bytes: []const u8, offset: u32) u16 {
    assert(offset + 2 <= bytes.len);
    assert(bytes.len >= 2);
    const high: u16 = bytes[offset];
    const low: u16 = bytes[offset + 1];
    const value: u16 = (high << 8) | low;
    assert(value <= 0xffff);
    return value;
}

//
// Reads a four-byte big-endian integer at offset in bytes, for time-to-live
// values and the SOA counters. The caller checks the range before calling.
//
pub fn read_u32(bytes: []const u8, offset: u32) u32 {
    assert(offset + 4 <= bytes.len);
    assert(bytes.len >= 4);
    var value: u32 = 0;
    var index: u32 = 0;
    while (index < 4) {
        value = (value << 8) | bytes[offset + index];
        index += 1;
    }
    assert(index == 4);
    return value;
}

//
// Writes a two-byte big-endian integer at offset in buffer, for building a
// query header and question. The caller checks the range before calling.
//
pub fn write_u16(buffer: []u8, offset: u32, value: u16) void {
    assert(offset + 2 <= buffer.len);
    assert(buffer.len >= 2);
    buffer[offset] = @intCast(value >> 8);
    buffer[offset + 1] = @intCast(value & 0xff);
    assert(read_u16(buffer, offset) == value);
}

//
// Checks one byte of a text label for build_query: letters, digits and the
// punctuation hostnames and service names use are welcome, while spaces,
// controls, the dot that separates labels and the zero byte are refused, so
// a name a caller passes cannot smuggle a second label or end a label
// early. Bytes above ASCII pass, because international names reach this
// layer already converted to punycode or as UTF-8 labels a resolver may
// still be asked about.
//
pub fn is_label_byte(byte: u8) bool {
    assert(byte <= 0xff);
    if (byte <= ' ') {
        return false;
    }
    if (byte == 0x7f) {
        return false;
    }
    if (byte == '.') {
        return false;
    }
    return true;
}

//
// Validates dotted name text and returns its wire-format length in bytes,
// counting one length byte per label and the final zero byte, or null when
// the name is empty, holds an empty label anywhere except one trailing dot,
// holds a label over 63 bytes or a refused byte, or exceeds the 255-byte
// wire limit. The root name "." is valid and measures one byte. build_query
// uses the length to size its output before writing any of it.
//
pub fn dns_name_wire_length(name: []const u8) ?u32 {
    assert(name.len <= std.math.maxInt(u32));
    if (name.len == 0) {
        return null;
    }
    if (std.mem.eql(u8, name, ".")) {
        return 1;
    }
    var text_length: u32 = @intCast(name.len);
    if (name[name.len - 1] == '.') {
        text_length -= 1;
    }
    if (text_length == 0) {
        return null;
    }
    var wire_length: u32 = 1;
    var label_start: u32 = 0;
    var index: u32 = 0;
    while (index <= text_length) {
        var at_boundary: bool = false;
        if (index == text_length) {
            at_boundary = true;
        }
        if (index < text_length) {
            if (name[index] == '.') {
                at_boundary = true;
            }
        }
        if (at_boundary) {
            const label_length: u32 = index - label_start;
            if (label_length == 0) {
                return null;
            }
            if (label_length > max_label_length) {
                return null;
            }
            wire_length += label_length + 1;
            if (wire_length > max_name_wire_length) {
                return null;
            }
            label_start = index + 1;
        } else {
            if (!is_label_byte(name[index])) {
                return null;
            }
        }
        index += 1;
    }
    assert(wire_length >= 2);
    assert(wire_length <= max_name_wire_length);
    return wire_length;
}

//
// Builds a one-question query for name and qtype into buffer and returns
// the message length in bytes, or null when the name fails validation, the
// query type is zero, or the buffer cannot hold the message. The header
// carries the caller-chosen identifier, the recursion-desired flag when
// asked for, one question and no other sections, and the question asks for
// class IN, which is every query node:dns sends. The node:dns layer sends
// the returned slice over UDP, or over TCP behind a two-byte length it adds
// itself.
//
pub fn build_query(
    buffer: []u8,
    id: u16,
    name: []const u8,
    qtype: u16,
    recursion_desired: bool,
) ?usize {
    assert(name.len <= std.math.maxInt(u32));
    assert(buffer.len <= std.math.maxInt(u32));
    if (qtype == 0) {
        return null;
    }
    const wire_length = dns_name_wire_length(name) orelse {
        return null;
    };
    const total_length: u32 = header_size + wire_length + 4;
    if (total_length > buffer.len) {
        return null;
    }
    var index: u32 = 0;
    while (index < header_size) {
        buffer[index] = 0;
        index += 1;
    }
    write_u16(buffer, 0, id);
    if (recursion_desired) {
        write_u16(buffer, 2, 0x0100);
    }
    write_u16(buffer, 4, 1);
    var position: u32 = header_size;
    if (!std.mem.eql(u8, name, ".")) {
        var text_length: u32 = @intCast(name.len);
        if (name[name.len - 1] == '.') {
            text_length -= 1;
        }
        var label_start: u32 = 0;
        var scan: u32 = 0;
        while (scan <= text_length) {
            var at_boundary: bool = false;
            if (scan == text_length) {
                at_boundary = true;
            }
            if (scan < text_length) {
                if (name[scan] == '.') {
                    at_boundary = true;
                }
            }
            if (at_boundary) {
                const label_length: u32 = scan - label_start;
                assert(label_length >= 1);
                assert(label_length <= max_label_length);
                buffer[position] = @intCast(label_length);
                position += 1;
                var copy_index: u32 = 0;
                while (copy_index < label_length) {
                    buffer[position] = name[label_start + copy_index];
                    position += 1;
                    copy_index += 1;
                }
                label_start = scan + 1;
            }
            scan += 1;
        }
    }
    buffer[position] = 0;
    position += 1;
    write_u16(buffer, position, qtype);
    position += 2;
    write_u16(buffer, position, class_in);
    position += 2;
    assert(position == total_length);
    assert(position <= buffer.len);
    return position;
}

//
// Holds where a decoded name ended: the length of the dotted text written
// into the caller buffer, and the offset in the message just past the name
// as stored there, which is past the two pointer bytes when the stored
// name ends in a compression pointer rather than past the pointed-to
// labels. Record parsing needs the second value to find the fields that
// follow a name, so it is reported beside the text length.
//
pub const NameDecode = struct {
    //
    // The length of the dotted text written into the caller buffer, without
    // a trailing dot, or one for the root name written as a single dot.
    //
    length: u32,

    //
    // The offset just past the name as stored at the starting offset,
    // counting a trailing compression pointer as two bytes.
    //
    next_offset: u32,
};

//
// Decodes the possibly compressed name stored at offset in message into
// out as dotted text without a trailing dot, the root as a single dot, and
// returns the text length and the offset past the stored name. Returns
// null when a label or pointer runs past the message, a pointer targets
// outside the message or revisits a target already followed on this chain
// (a loop), a reserved label form appears, a label holds a refused byte,
// the expanded name exceeds the wire limit, or out cannot hold the text.
// The visited-target list and the wire-length count bound the work a
// hostile message can cause, so decoding always ends.
//
pub fn decode_name_detailed(message: []const u8, offset: u32, out: []u8) ?NameDecode {
    assert(message.len <= std.math.maxInt(u32));
    assert(out.len <= std.math.maxInt(u32));
    if (offset >= message.len) {
        return null;
    }
    var position: u32 = offset;
    var next_offset: u32 = 0;
    var have_next_offset: bool = false;
    var out_length: u32 = 0;
    var wire_length: u32 = 1;
    var visited_targets: [64]u32 = [_]u32{0} ** 64;
    var visited_count: u32 = 0;
    var steps: u32 = 0;
    while (steps < 512) {
        steps += 1;
        if (position >= message.len) {
            return null;
        }
        const length_byte: u8 = message[position];
        if (length_byte == 0) {
            if (!have_next_offset) {
                next_offset = position + 1;
                have_next_offset = true;
            }
            break;
        }
        if (length_byte & 0xc0 == 0xc0) {
            if (position + 2 > message.len) {
                return null;
            }
            const high: u32 = length_byte & 0x3f;
            const target: u32 = (high << 8) | message[position + 1];
            if (target >= message.len) {
                return null;
            }
            var visited_index: u32 = 0;
            while (visited_index < visited_count) {
                if (visited_targets[visited_index] == target) {
                    return null;
                }
                visited_index += 1;
            }
            if (visited_count >= visited_targets.len) {
                return null;
            }
            visited_targets[visited_count] = target;
            visited_count += 1;
            if (!have_next_offset) {
                next_offset = position + 2;
                have_next_offset = true;
            }
            position = target;
            continue;
        }
        if (length_byte & 0xc0 != 0) {
            return null;
        }
        const label_length: u32 = length_byte;
        assert(label_length >= 1);
        assert(label_length <= max_label_length);
        wire_length += label_length + 1;
        if (wire_length > max_name_wire_length) {
            return null;
        }
        if (position + 1 + label_length > message.len) {
            return null;
        }
        var needed: u32 = out_length + label_length;
        if (out_length > 0) {
            needed += 1;
        }
        if (needed > out.len) {
            return null;
        }
        if (out_length > 0) {
            out[out_length] = '.';
            out_length += 1;
        }
        var copy_index: u32 = 0;
        while (copy_index < label_length) {
            const byte: u8 = message[position + 1 + copy_index];
            if (!is_label_byte(byte)) {
                return null;
            }
            out[out_length] = byte;
            out_length += 1;
            copy_index += 1;
        }
        position += 1 + label_length;
    }
    if (!have_next_offset) {
        return null;
    }
    if (out_length == 0) {
        if (out.len < 1) {
            return null;
        }
        out[0] = '.';
        out_length = 1;
    }
    assert(out_length >= 1);
    assert(out_length <= out.len);
    assert(next_offset > offset);
    assert(next_offset <= message.len);
    return .{
        .length = out_length,
        .next_offset = next_offset,
    };
}

//
// Decodes the possibly compressed name stored at offset in message into
// out and returns the dotted text slice, or null for every malformed form
// decode_name_detailed refuses. Record data decoders and the node:dns
// layer use this form when only the text matters.
//
pub fn decode_name(message: []const u8, offset: u32, out: []u8) ?[]u8 {
    assert(message.len <= std.math.maxInt(u32));
    assert(out.len <= std.math.maxInt(u32));
    const decoded = decode_name_detailed(message, offset, out) orelse {
        return null;
    };
    assert(decoded.length >= 1);
    assert(decoded.length <= out.len);
    return out[0..decoded.length];
}

//
// Validates the possibly compressed name stored at offset in message and
// returns the offset just past it as stored, or null when the name is
// malformed. Section skipping uses this to step over names whose text the
// caller does not need, with the same loop and bounds checks decoding
// applies, so a skipped name is held to the same standard as a read one.
//
pub fn skip_name(message: []const u8, offset: u32) ?u32 {
    assert(message.len <= std.math.maxInt(u32));
    assert(offset <= std.math.maxInt(u32));
    var scratch: [256]u8 = [_]u8{0} ** 256;
    const decoded = decode_name_detailed(message, offset, &scratch) orelse {
        return null;
    };
    assert(decoded.next_offset > offset);
    assert(decoded.next_offset <= message.len);
    return decoded.next_offset;
}

//
// Holds one parsed answer record: the decoded owner name in its own fixed
// buffer, the numeric type and class, the time to live in seconds, and the
// offset and length of the record data inside the message the caller keeps
// hold of. The record data stays in the message because names inside it
// may be compression pointers into the rest of the message, so the data
// decoders take the message beside the record. A caller provides an array
// of these and parse_response fills as many as the array holds.
//
pub const Answer = struct {
    //
    // The decoded owner name as dotted text without a trailing dot, the
    // root as a single dot, in the first name_length bytes.
    //
    name_buffer: [256]u8 = [_]u8{0} ** 256,

    //
    // The length of the owner name text in name_buffer.
    //
    name_length: u32 = 0,

    //
    // The numeric record type, matching a RecordType value for the types
    // this file decodes and carrying any other value through unchanged.
    //
    record_type: u16 = 0,

    //
    // The numeric record class, class_in for ordinary answers.
    //
    record_class: u16 = 0,

    //
    // The time to live in seconds, as the server sent it.
    //
    ttl: u32 = 0,

    //
    // The offset of the record data inside the parsed message.
    //
    data_offset: u32 = 0,

    //
    // The length of the record data in bytes.
    //
    data_length: u32 = 0,

    //
    // Returns the decoded owner name text, so a caller reads the name
    // without slicing the fixed buffer itself.
    //
    pub fn name(answer: *const Answer) []const u8 {
        assert(answer.name_length <= answer.name_buffer.len);
        assert(answer.data_length <= std.math.maxInt(u32));
        return answer.name_buffer[0..answer.name_length];
    }

    //
    // Returns the record data as a slice of message, so a caller that
    // handles a record type itself reads the raw bytes. The caller passes
    // the same message parse_response read the record from.
    //
    pub fn rdata(answer: *const Answer, message: []const u8) []const u8 {
        assert(answer.data_offset + answer.data_length <= message.len);
        assert(answer.name_length <= answer.name_buffer.len);
        return message[answer.data_offset .. answer.data_offset + answer.data_length];
    }
};

//
// Holds the outcome of a response that parsed: how many answer records
// were stored, the response code and header flags the node:dns layer acts
// on, the section counts the header declared, and whether the answer
// section held more records than the caller array could store, so the
// caller can retry with a larger array instead of silently losing records.
//
pub const ParseOk = struct {
    //
    // The count of answer records stored in the caller array.
    //
    answer_count: u32,

    //
    // The response code from the low four flag bits, rcode_no_error for a
    // successful answer and rcode_name_error for a missing name.
    //
    rcode: u16,

    //
    // Whether the server marked the message truncated, which tells the
    // caller to ask again over TCP. A truncated message may parse with
    // fewer stored records than its header counts declare.
    //
    truncated: bool,

    //
    // Whether the answering server holds authority for the name.
    //
    authoritative: bool,

    //
    // Whether the server offers recursion, which the node:dns layer does
    // not act on and reports only for completeness of the header.
    //
    recursion_available: bool,

    //
    // The question count the header declared.
    //
    question_count: u32,

    //
    // The authority record count the header declared. Authority records
    // are validated and skipped, not stored.
    //
    authority_count: u32,

    //
    // The additional record count the header declared. Additional records
    // are validated and skipped, not stored.
    //
    additional_count: u32,

    //
    // Whether the answer section held records beyond the caller array,
    // which were validated and skipped rather than stored.
    //
    answers_overflow: bool,
};

//
// Reports a parsed response or a malformed one. Malformed covers a short
// header, an identifier that does not match the query, a message that is
// not a response, and any structural fault in a message the server did
// not mark truncated. A truncated message instead parses as far as its
// complete records reach, because the caller discards it and asks again
// over TCP either way, and the truncated flag is the part it needs.
//
pub const ParseResult = union(enum) {
    ok: ParseOk,
    malformed: void,
};

//
// Parses the record stored at offset in message into answer when answer is
// not null, validates it either way, and returns the offset just past it,
// or null when the name is malformed, the fixed fields run past the
// message, or the declared record data length runs past the message. The
// record data itself is not decoded here, because its form depends on the
// record type and the decoders below check it when a caller reads it.
//
pub fn parse_record(message: []const u8, offset: u32, answer: ?*Answer) ?u32 {
    assert(message.len <= std.math.maxInt(u32));
    assert(offset <= std.math.maxInt(u32));
    var scratch: [256]u8 = [_]u8{0} ** 256;
    var name_out: []u8 = &scratch;
    if (answer) |target| {
        name_out = &target.name_buffer;
    }
    const decoded = decode_name_detailed(message, offset, name_out) orelse {
        return null;
    };
    const fields_offset: u32 = decoded.next_offset;
    if (fields_offset + 10 > message.len) {
        return null;
    }
    const record_type: u16 = read_u16(message, fields_offset);
    const record_class: u16 = read_u16(message, fields_offset + 2);
    const ttl: u32 = read_u32(message, fields_offset + 4);
    const data_length: u32 = read_u16(message, fields_offset + 8);
    const data_offset: u32 = fields_offset + 10;
    if (data_offset + data_length > message.len) {
        return null;
    }
    if (answer) |target| {
        target.name_length = decoded.length;
        target.record_type = record_type;
        target.record_class = record_class;
        target.ttl = ttl;
        target.data_offset = data_offset;
        target.data_length = data_length;
    }
    assert(data_offset + data_length <= message.len);
    assert(decoded.length >= 1);
    return data_offset + data_length;
}

//
// Parses a response message whose identifier must equal expected_id,
// storing answer records into answers and validating and skipping the
// question, authority and additional sections. Returns the stored count,
// response code and flags, or malformed for a short header, a mismatched
// identifier, a message without the response flag, or a structural fault
// in a message not marked truncated. When the truncated flag is set, a
// structural fault ends parsing and the records completed before it are
// reported with the flag, so the caller retries over TCP. Records beyond
// the caller array set answers_overflow and are skipped after validation.
// Bytes after the declared sections are ignored, because some servers pad
// a message and the counts already describe every record in it.
//
pub fn parse_response(bytes: []const u8, expected_id: u16, answers: []Answer) ParseResult {
    assert(bytes.len <= std.math.maxInt(u32));
    assert(answers.len <= std.math.maxInt(u32));
    if (bytes.len < header_size) {
        return .malformed;
    }
    const id: u16 = read_u16(bytes, 0);
    if (id != expected_id) {
        return .malformed;
    }
    const flags: u16 = read_u16(bytes, 2);
    if (flags & 0x8000 == 0) {
        return .malformed;
    }
    var result: ParseOk = .{
        .answer_count = 0,
        .rcode = flags & 0x000f,
        .truncated = flags & 0x0200 != 0,
        .authoritative = flags & 0x0400 != 0,
        .recursion_available = flags & 0x0080 != 0,
        .question_count = read_u16(bytes, 4),
        .authority_count = read_u16(bytes, 8),
        .additional_count = read_u16(bytes, 10),
        .answers_overflow = false,
    };
    const declared_answers: u32 = read_u16(bytes, 6);
    var position: u32 = header_size;
    var question_index: u32 = 0;
    while (question_index < result.question_count) {
        const after_name = skip_name(bytes, position) orelse {
            if (result.truncated) {
                return .{
                    .ok = result,
                };
            }
            return .malformed;
        };
        if (after_name + 4 > bytes.len) {
            if (result.truncated) {
                return .{
                    .ok = result,
                };
            }
            return .malformed;
        }
        position = after_name + 4;
        question_index += 1;
    }
    var answer_index: u32 = 0;
    while (answer_index < declared_answers) {
        var target: ?*Answer = null;
        if (result.answer_count < answers.len) {
            target = &answers[result.answer_count];
        } else {
            result.answers_overflow = true;
        }
        const after_record = parse_record(bytes, position, target) orelse {
            if (result.truncated) {
                return .{
                    .ok = result,
                };
            }
            return .malformed;
        };
        if (target != null) {
            result.answer_count += 1;
        }
        position = after_record;
        answer_index += 1;
    }
    const skipped_count: u32 = result.authority_count + result.additional_count;
    var skipped_index: u32 = 0;
    while (skipped_index < skipped_count) {
        const after_record = parse_record(bytes, position, null) orelse {
            if (result.truncated) {
                return .{
                    .ok = result,
                };
            }
            return .malformed;
        };
        position = after_record;
        skipped_index += 1;
    }
    assert(result.answer_count <= answers.len);
    assert(position <= bytes.len);
    return .{
        .ok = result,
    };
}

//
// Returns the record data of answer as a slice of message after checking
// the offset and length lie inside the message, or null when they do not,
// so every decoder below starts from checked bounds even when a caller
// built the Answer value itself instead of taking it from parse_response.
//
pub fn checked_rdata(message: []const u8, answer: *const Answer) ?[]const u8 {
    assert(message.len <= std.math.maxInt(u32));
    assert(answer.data_length <= std.math.maxInt(u32));
    if (answer.data_offset > message.len) {
        return null;
    }
    if (answer.data_length > message.len - answer.data_offset) {
        return null;
    }
    const data: []const u8 = answer.rdata(message);
    assert(data.len == answer.data_length);
    return data;
}

//
// Decodes a name inside record data at the given offset within the data,
// requiring the stored name to end inside the data, and returns the text
// length and the offset within the data just past the stored name. The
// name may be a compression pointer into anywhere in the message, which
// is why the message and not only the data is passed. Decoders for MX,
// SRV, SOA and NAPTR records chain this with their fixed fields.
//
pub fn decode_rdata_name(
    message: []const u8,
    answer: *const Answer,
    data_offset_within: u32,
    out: []u8,
) ?NameDecode {
    assert(message.len <= std.math.maxInt(u32));
    assert(out.len <= std.math.maxInt(u32));
    const data = checked_rdata(message, answer) orelse {
        return null;
    };
    if (data_offset_within >= data.len) {
        return null;
    }
    const absolute_offset: u32 = answer.data_offset + data_offset_within;
    const decoded = decode_name_detailed(message, absolute_offset, out) orelse {
        return null;
    };
    if (decoded.next_offset > answer.data_offset + answer.data_length) {
        return null;
    }
    assert(decoded.next_offset > absolute_offset);
    assert(decoded.length >= 1);
    return .{
        .length = decoded.length,
        .next_offset = decoded.next_offset - answer.data_offset,
    };
}

//
// Decodes an A record into its four address bytes, or null when the record
// type is not A or the data is not exactly four bytes, so a caller never
// formats an address out of a record that holds something else.
//
pub fn decode_a(message: []const u8, answer: *const Answer) ?[4]u8 {
    assert(message.len <= std.math.maxInt(u32));
    assert(answer.data_length <= std.math.maxInt(u32));
    if (answer.record_type != RecordType.A) {
        return null;
    }
    const data = checked_rdata(message, answer) orelse {
        return null;
    };
    if (data.len != 4) {
        return null;
    }
    const address: [4]u8 = .{
        data[0],
        data[1],
        data[2],
        data[3],
    };
    assert(address.len == 4);
    return address;
}

//
// Decodes an AAAA record into its sixteen address bytes, or null when the
// record type is not AAAA or the data is not exactly sixteen bytes.
//
pub fn decode_aaaa(message: []const u8, answer: *const Answer) ?[16]u8 {
    assert(message.len <= std.math.maxInt(u32));
    assert(answer.data_length <= std.math.maxInt(u32));
    if (answer.record_type != RecordType.AAAA) {
        return null;
    }
    const data = checked_rdata(message, answer) orelse {
        return null;
    };
    if (data.len != 16) {
        return null;
    }
    var address: [16]u8 = [_]u8{0} ** 16;
    var index: u32 = 0;
    while (index < 16) {
        address[index] = data[index];
        index += 1;
    }
    assert(index == 16);
    return address;
}

//
// Decodes a record whose whole data is one name, the NS, CNAME and PTR
// forms node:dns returns as a hostname string, into out. Returns null when
// the record type is none of those three, the name is malformed, or bytes
// follow the stored name inside the data.
//
pub fn decode_name_record(message: []const u8, answer: *const Answer, out: []u8) ?[]u8 {
    assert(message.len <= std.math.maxInt(u32));
    assert(out.len <= std.math.maxInt(u32));
    var type_matches: bool = false;
    if (answer.record_type == RecordType.NS) {
        type_matches = true;
    }
    if (answer.record_type == RecordType.CNAME) {
        type_matches = true;
    }
    if (answer.record_type == RecordType.PTR) {
        type_matches = true;
    }
    if (!type_matches) {
        return null;
    }
    const decoded = decode_rdata_name(message, answer, 0, out) orelse {
        return null;
    };
    if (decoded.next_offset != answer.data_length) {
        return null;
    }
    assert(decoded.length >= 1);
    assert(decoded.length <= out.len);
    return out[0..decoded.length];
}

//
// Holds a decoded MX record: the preference value and the mail exchange
// hostname in its own fixed buffer, matching the object node:dns returns
// from resolveMx with priority and exchange properties.
//
pub const Mx = struct {
    //
    // The preference value, lower values preferred first.
    //
    priority: u16,

    //
    // The exchange hostname as dotted text in the first exchange_length
    // bytes.
    //
    exchange_buffer: [256]u8,

    //
    // The length of the exchange hostname text.
    //
    exchange_length: u32,

    //
    // Returns the exchange hostname text without slicing the buffer.
    //
    pub fn exchange(record: *const Mx) []const u8 {
        assert(record.exchange_length <= record.exchange_buffer.len);
        assert(record.exchange_length >= 1);
        return record.exchange_buffer[0..record.exchange_length];
    }
};

//
// Decodes an MX record into its priority and exchange hostname, or null
// when the record type is not MX, the data is too short for the priority
// and a name, the exchange name is malformed, or bytes follow it.
//
pub fn decode_mx(message: []const u8, answer: *const Answer) ?Mx {
    assert(message.len <= std.math.maxInt(u32));
    assert(answer.data_length <= std.math.maxInt(u32));
    if (answer.record_type != RecordType.MX) {
        return null;
    }
    const data = checked_rdata(message, answer) orelse {
        return null;
    };
    if (data.len < 3) {
        return null;
    }
    var record: Mx = .{
        .priority = read_u16(data, 0),
        .exchange_buffer = [_]u8{0} ** 256,
        .exchange_length = 0,
    };
    const decoded = decode_rdata_name(message, answer, 2, &record.exchange_buffer) orelse {
        return null;
    };
    if (decoded.next_offset != answer.data_length) {
        return null;
    }
    record.exchange_length = decoded.length;
    assert(record.exchange_length >= 1);
    assert(record.exchange_length <= record.exchange_buffer.len);
    return record;
}

//
// Holds a decoded SRV record: priority, weight and port, and the target
// hostname in its own fixed buffer, matching the object node:dns returns
// from resolveSrv. A target of a single dot means the service is not
// available at this domain, as RFC 2782 defines, and is reported as sent.
//
pub const Srv = struct {
    //
    // The priority value, lower values preferred first.
    //
    priority: u16,

    //
    // The weight for choosing among targets of equal priority.
    //
    weight: u16,

    //
    // The port the service listens on at the target.
    //
    port: u16,

    //
    // The target hostname as dotted text in the first name_length bytes.
    //
    name_buffer: [256]u8,

    //
    // The length of the target hostname text.
    //
    name_length: u32,

    //
    // Returns the target hostname text without slicing the buffer.
    //
    pub fn name(record: *const Srv) []const u8 {
        assert(record.name_length <= record.name_buffer.len);
        assert(record.name_length >= 1);
        return record.name_buffer[0..record.name_length];
    }
};

//
// Decodes an SRV record into priority, weight, port and target hostname,
// or null when the record type is not SRV, the data is too short for the
// three fixed fields and a name, the target is malformed, or bytes
// follow it.
//
pub fn decode_srv(message: []const u8, answer: *const Answer) ?Srv {
    assert(message.len <= std.math.maxInt(u32));
    assert(answer.data_length <= std.math.maxInt(u32));
    if (answer.record_type != RecordType.SRV) {
        return null;
    }
    const data = checked_rdata(message, answer) orelse {
        return null;
    };
    if (data.len < 7) {
        return null;
    }
    var record: Srv = .{
        .priority = read_u16(data, 0),
        .weight = read_u16(data, 2),
        .port = read_u16(data, 4),
        .name_buffer = [_]u8{0} ** 256,
        .name_length = 0,
    };
    const decoded = decode_rdata_name(message, answer, 6, &record.name_buffer) orelse {
        return null;
    };
    if (decoded.next_offset != answer.data_length) {
        return null;
    }
    record.name_length = decoded.length;
    assert(record.name_length >= 1);
    assert(record.name_length <= record.name_buffer.len);
    return record;
}

//
// Holds a decoded SOA record: the primary nameserver and responsible
// mailbox hostnames in fixed buffers, and the five counters, matching the
// object node:dns returns from resolveSoa. The mailbox name keeps its wire
// form, where the first label is the local part, as node:dns reports it.
//
pub const Soa = struct {
    //
    // The primary nameserver hostname in the first nsname_length bytes.
    //
    nsname_buffer: [256]u8,

    //
    // The length of the primary nameserver hostname text.
    //
    nsname_length: u32,

    //
    // The responsible mailbox name in the first hostmaster_length bytes.
    //
    hostmaster_buffer: [256]u8,

    //
    // The length of the responsible mailbox name text.
    //
    hostmaster_length: u32,

    //
    // The zone serial number.
    //
    serial: u32,

    //
    // The refresh interval in seconds.
    //
    refresh: u32,

    //
    // The retry interval in seconds.
    //
    retry: u32,

    //
    // The expire interval in seconds.
    //
    expire: u32,

    //
    // The minimum time to live in seconds, also the negative-answer
    // caching time.
    //
    minttl: u32,

    //
    // Returns the primary nameserver hostname text.
    //
    pub fn nsname(record: *const Soa) []const u8 {
        assert(record.nsname_length <= record.nsname_buffer.len);
        assert(record.nsname_length >= 1);
        return record.nsname_buffer[0..record.nsname_length];
    }

    //
    // Returns the responsible mailbox name text.
    //
    pub fn hostmaster(record: *const Soa) []const u8 {
        assert(record.hostmaster_length <= record.hostmaster_buffer.len);
        assert(record.hostmaster_length >= 1);
        return record.hostmaster_buffer[0..record.hostmaster_length];
    }
};

//
// Decodes an SOA record into its two names and five counters, or null
// when the record type is not SOA, either name is malformed, or the data
// does not end exactly twenty bytes after the second name. The counters
// are read as unsigned values, as node:dns reports them.
//
pub fn decode_soa(message: []const u8, answer: *const Answer) ?Soa {
    assert(message.len <= std.math.maxInt(u32));
    assert(answer.data_length <= std.math.maxInt(u32));
    if (answer.record_type != RecordType.SOA) {
        return null;
    }
    const data = checked_rdata(message, answer) orelse {
        return null;
    };
    if (data.len < 22) {
        return null;
    }
    var record: Soa = .{
        .nsname_buffer = [_]u8{0} ** 256,
        .nsname_length = 0,
        .hostmaster_buffer = [_]u8{0} ** 256,
        .hostmaster_length = 0,
        .serial = 0,
        .refresh = 0,
        .retry = 0,
        .expire = 0,
        .minttl = 0,
    };
    const first = decode_rdata_name(message, answer, 0, &record.nsname_buffer) orelse {
        return null;
    };
    record.nsname_length = first.length;
    const second = decode_rdata_name(
        message,
        answer,
        first.next_offset,
        &record.hostmaster_buffer,
    ) orelse {
        return null;
    };
    record.hostmaster_length = second.length;
    if (second.next_offset + 20 != answer.data_length) {
        return null;
    }
    const counters_offset: u32 = second.next_offset;
    record.serial = read_u32(data, counters_offset);
    record.refresh = read_u32(data, counters_offset + 4);
    record.retry = read_u32(data, counters_offset + 8);
    record.expire = read_u32(data, counters_offset + 12);
    record.minttl = read_u32(data, counters_offset + 16);
    assert(record.nsname_length >= 1);
    assert(record.hostmaster_length >= 1);
    return record;
}

//
// Walks the length-prefixed character strings of a TXT record one at a
// time, returning each chunk as a slice of the message. node:dns returns
// the chunks as an array of strings per record, so the caller collects
// them. decode_txt validates every chunk before handing out the iterator,
// so next never meets a malformed chunk mid-walk.
//
pub const TxtIterator = struct {
    //
    // The record data being walked, borrowed from the message.
    //
    data: []const u8,

    //
    // The offset of the next chunk length byte within data.
    //
    offset: u32 = 0,

    //
    // Returns the next chunk, which may be empty, or null when every chunk
    // has been returned. The chunk bytes are returned as sent, including
    // any bytes that are not printable text, because node:dns decodes
    // them as a string at its own layer.
    //
    pub fn next(iterator: *TxtIterator) ?[]const u8 {
        assert(iterator.offset <= iterator.data.len);
        assert(iterator.data.len <= std.math.maxInt(u32));
        if (iterator.offset >= iterator.data.len) {
            return null;
        }
        const chunk_length: u32 = iterator.data[iterator.offset];
        const chunk_start: u32 = iterator.offset + 1;
        assert(chunk_start + chunk_length <= iterator.data.len);
        iterator.offset = chunk_start + chunk_length;
        assert(iterator.offset <= iterator.data.len);
        return iterator.data[chunk_start .. chunk_start + chunk_length];
    }
};

//
// Validates a TXT record and returns an iterator over its chunks, or null
// when the record type is not TXT, the data is empty, or a chunk length
// runs past the data. A record holding one empty chunk is valid and
// yields one empty string, matching what servers send for an empty value.
//
pub fn decode_txt(message: []const u8, answer: *const Answer) ?TxtIterator {
    assert(message.len <= std.math.maxInt(u32));
    assert(answer.data_length <= std.math.maxInt(u32));
    if (answer.record_type != RecordType.TXT) {
        return null;
    }
    const data = checked_rdata(message, answer) orelse {
        return null;
    };
    if (data.len == 0) {
        return null;
    }
    var position: u32 = 0;
    var chunk_count: u32 = 0;
    while (position < data.len) {
        const chunk_length: u32 = data[position];
        position += 1;
        if (position + chunk_length > data.len) {
            return null;
        }
        position += chunk_length;
        chunk_count += 1;
    }
    assert(position == data.len);
    assert(chunk_count >= 1);
    return .{
        .data = data,
        .offset = 0,
    };
}

//
// Holds a decoded CAA record: whether the critical flag is set, the tag
// text in a fixed buffer, and the value as a slice of the message,
// matching the object node:dns returns from resolveCaa, whose property
// name is the tag. The value borrows the message because it can run to
// the record data length limit and needs no decoding.
//
pub const Caa = struct {
    //
    // Whether the critical flag bit is set, meaning a certificate
    // authority must understand the tag before issuing.
    //
    critical: bool,

    //
    // The tag text in the first tag_length bytes.
    //
    tag_buffer: [256]u8,

    //
    // The length of the tag text.
    //
    tag_length: u32,

    //
    // The value bytes, borrowed from the message, running to the end of
    // the record data and possibly empty.
    //
    value: []const u8,

    //
    // Returns the tag text without slicing the buffer.
    //
    pub fn tag(record: *const Caa) []const u8 {
        assert(record.tag_length <= record.tag_buffer.len);
        assert(record.tag_length >= 1);
        return record.tag_buffer[0..record.tag_length];
    }
};

//
// Decodes a CAA record into its critical flag, tag and value, or null
// when the record type is not CAA, the data is too short for the flag and
// tag length bytes, the tag is empty, runs past the data, or holds a byte
// outside letters and digits, which RFC 8659 limits tags to. Reserved
// flag bits beside the critical bit are ignored, as the RFC directs
// readers to ignore bits they do not know.
//
pub fn decode_caa(message: []const u8, answer: *const Answer) ?Caa {
    assert(message.len <= std.math.maxInt(u32));
    assert(answer.data_length <= std.math.maxInt(u32));
    if (answer.record_type != RecordType.CAA) {
        return null;
    }
    const data = checked_rdata(message, answer) orelse {
        return null;
    };
    if (data.len < 2) {
        return null;
    }
    const tag_length: u32 = data[1];
    if (tag_length == 0) {
        return null;
    }
    if (2 + tag_length > data.len) {
        return null;
    }
    var record: Caa = .{
        .critical = data[0] & 0x80 != 0,
        .tag_buffer = [_]u8{0} ** 256,
        .tag_length = tag_length,
        .value = data[2 + tag_length ..],
    };
    var index: u32 = 0;
    while (index < tag_length) {
        const byte: u8 = data[2 + index];
        var byte_ok: bool = false;
        if (byte >= 'a') {
            if (byte <= 'z') {
                byte_ok = true;
            }
        }
        if (byte >= 'A') {
            if (byte <= 'Z') {
                byte_ok = true;
            }
        }
        if (byte >= '0') {
            if (byte <= '9') {
                byte_ok = true;
            }
        }
        if (!byte_ok) {
            return null;
        }
        record.tag_buffer[index] = byte;
        index += 1;
    }
    assert(record.tag_length >= 1);
    assert(record.tag_length <= record.tag_buffer.len);
    return record;
}

//
// Holds a decoded NAPTR record: order and preference, the flags, service
// and regexp character strings in fixed buffers, and the replacement
// hostname, matching the object node:dns returns from resolveNaptr. Each
// character string holds at most 255 bytes by its length byte, so a
// 256-byte buffer always fits one.
//
pub const Naptr = struct {
    //
    // The order value, lower values processed first.
    //
    order: u16,

    //
    // The preference value among records of equal order.
    //
    preference: u16,

    //
    // The flags string in the first flags_length bytes.
    //
    flags_buffer: [256]u8,

    //
    // The length of the flags string.
    //
    flags_length: u32,

    //
    // The service string in the first service_length bytes.
    //
    service_buffer: [256]u8,

    //
    // The length of the service string.
    //
    service_length: u32,

    //
    // The regexp string in the first regexp_length bytes.
    //
    regexp_buffer: [256]u8,

    //
    // The length of the regexp string.
    //
    regexp_length: u32,

    //
    // The replacement hostname in the first replacement_length bytes.
    //
    replacement_buffer: [256]u8,

    //
    // The length of the replacement hostname text.
    //
    replacement_length: u32,

    //
    // Returns the flags string without slicing the buffer.
    //
    pub fn flags(record: *const Naptr) []const u8 {
        assert(record.flags_length <= record.flags_buffer.len);
        assert(record.service_length <= record.service_buffer.len);
        return record.flags_buffer[0..record.flags_length];
    }

    //
    // Returns the service string without slicing the buffer.
    //
    pub fn service(record: *const Naptr) []const u8 {
        assert(record.service_length <= record.service_buffer.len);
        assert(record.flags_length <= record.flags_buffer.len);
        return record.service_buffer[0..record.service_length];
    }

    //
    // Returns the regexp string without slicing the buffer.
    //
    pub fn regexp(record: *const Naptr) []const u8 {
        assert(record.regexp_length <= record.regexp_buffer.len);
        assert(record.replacement_length <= record.replacement_buffer.len);
        return record.regexp_buffer[0..record.regexp_length];
    }

    //
    // Returns the replacement hostname text without slicing the buffer.
    //
    pub fn replacement(record: *const Naptr) []const u8 {
        assert(record.replacement_length <= record.replacement_buffer.len);
        assert(record.replacement_length >= 1);
        return record.replacement_buffer[0..record.replacement_length];
    }
};

//
// Copies one length-prefixed character string from data at position into
// out and returns its length and the position just past it, or null when
// the length byte or the string runs past the data. NAPTR decoding chains
// three of these before its replacement name.
//
pub fn read_character_string(
    data: []const u8,
    position: u32,
    out: []u8,
) ?NameDecode {
    assert(data.len <= std.math.maxInt(u32));
    assert(out.len <= std.math.maxInt(u32));
    if (position >= data.len) {
        return null;
    }
    const string_length: u32 = data[position];
    if (position + 1 + string_length > data.len) {
        return null;
    }
    if (string_length > out.len) {
        return null;
    }
    var index: u32 = 0;
    while (index < string_length) {
        out[index] = data[position + 1 + index];
        index += 1;
    }
    assert(index == string_length);
    assert(position + 1 + string_length <= data.len);
    return .{
        .length = string_length,
        .next_offset = position + 1 + string_length,
    };
}

//
// Decodes a NAPTR record into order, preference, flags, service, regexp
// and replacement hostname, or null when the record type is not NAPTR, a
// character string runs past the data, the replacement name is malformed,
// or bytes follow it.
//
pub fn decode_naptr(message: []const u8, answer: *const Answer) ?Naptr {
    assert(message.len <= std.math.maxInt(u32));
    assert(answer.data_length <= std.math.maxInt(u32));
    if (answer.record_type != RecordType.NAPTR) {
        return null;
    }
    const data = checked_rdata(message, answer) orelse {
        return null;
    };
    if (data.len < 8) {
        return null;
    }
    var record: Naptr = .{
        .order = read_u16(data, 0),
        .preference = read_u16(data, 2),
        .flags_buffer = [_]u8{0} ** 256,
        .flags_length = 0,
        .service_buffer = [_]u8{0} ** 256,
        .service_length = 0,
        .regexp_buffer = [_]u8{0} ** 256,
        .regexp_length = 0,
        .replacement_buffer = [_]u8{0} ** 256,
        .replacement_length = 0,
    };
    const flags_part = read_character_string(data, 4, &record.flags_buffer) orelse {
        return null;
    };
    record.flags_length = flags_part.length;
    const service_part = read_character_string(
        data,
        flags_part.next_offset,
        &record.service_buffer,
    ) orelse {
        return null;
    };
    record.service_length = service_part.length;
    const regexp_part = read_character_string(
        data,
        service_part.next_offset,
        &record.regexp_buffer,
    ) orelse {
        return null;
    };
    record.regexp_length = regexp_part.length;
    const replacement_part = decode_rdata_name(
        message,
        answer,
        regexp_part.next_offset,
        &record.replacement_buffer,
    ) orelse {
        return null;
    };
    if (replacement_part.next_offset != answer.data_length) {
        return null;
    }
    record.replacement_length = replacement_part.length;
    assert(record.replacement_length >= 1);
    assert(record.flags_length <= 255);
    return record;
}

//
// Holds a decoded TLSA record: the certificate usage, selector and
// matching type bytes, and the certificate association data as a slice of
// the message, matching the object node:dns returns from resolveTlsa,
// whose data property carries these bytes. The data borrows the message
// because it can be long and needs no decoding.
//
pub const Tlsa = struct {
    //
    // The certificate usage byte.
    //
    usage: u8,

    //
    // The selector byte.
    //
    selector: u8,

    //
    // The matching type byte.
    //
    matching_type: u8,

    //
    // The certificate association data, borrowed from the message,
    // running to the end of the record data and possibly empty when a
    // server sends only the three fixed bytes.
    //
    data: []const u8,
};

//
// Decodes a TLSA record into its three fixed bytes and association data,
// or null when the record type is not TLSA or the data is shorter than
// the three fixed bytes.
//
pub fn decode_tlsa(message: []const u8, answer: *const Answer) ?Tlsa {
    assert(message.len <= std.math.maxInt(u32));
    assert(answer.data_length <= std.math.maxInt(u32));
    if (answer.record_type != RecordType.TLSA) {
        return null;
    }
    const data = checked_rdata(message, answer) orelse {
        return null;
    };
    if (data.len < 3) {
        return null;
    }
    const record: Tlsa = .{
        .usage = data[0],
        .selector = data[1],
        .matching_type = data[2],
        .data = data[3..],
    };
    assert(record.data.len + 3 == data.len);
    return record;
}

//
// Parses strict dotted-decimal IPv4 text into four address bytes, or null
// when the text is not exactly four decimal parts of one to three digits
// each, a part exceeds 255, a part carries a leading zero, or any other
// character appears. This matches the strictness of Node.js net.isIP,
// which refuses forms such as 01.2.3.4, 1.2.3 and 1.2.3.4.5, so an
// address node:dns accepts here is one Node.js accepts as an address
// rather than a hostname.
//
pub fn parse_ipv4(text: []const u8) ?[4]u8 {
    assert(text.len <= std.math.maxInt(u32));
    if (text.len < 7) {
        return null;
    }
    if (text.len > 15) {
        return null;
    }
    var address: [4]u8 = [_]u8{0} ** 4;
    var part_index: u32 = 0;
    var position: u32 = 0;
    while (part_index < 4) {
        var value: u32 = 0;
        var digit_count: u32 = 0;
        while (position < text.len) {
            const byte: u8 = text[position];
            if (byte < '0') {
                break;
            }
            if (byte > '9') {
                break;
            }
            value = value * 10 + (byte - '0');
            digit_count += 1;
            position += 1;
            if (digit_count > 3) {
                return null;
            }
        }
        if (digit_count == 0) {
            return null;
        }
        if (digit_count > 1) {
            const first_digit: u8 = text[position - digit_count];
            if (first_digit == '0') {
                return null;
            }
        }
        if (value > 255) {
            return null;
        }
        address[part_index] = @intCast(value);
        part_index += 1;
        if (part_index < 4) {
            if (position >= text.len) {
                return null;
            }
            if (text[position] != '.') {
                return null;
            }
            position += 1;
        }
    }
    if (position != text.len) {
        return null;
    }
    assert(part_index == 4);
    return address;
}

//
// Holds a parsed IPv6 address with its zone scope text: the sixteen
// address bytes and the scope after a percent sign, borrowed from the
// input text and empty when the text carried no scope. Node.js accepts a
// scope on IPv6 text, as in fe80::1%eth0, so the parser keeps it beside
// the bytes for callers that bind or connect with it, while parse_ipv6
// drops it for callers that only need the address.
//
pub const Ipv6Address = struct {
    //
    // The sixteen address bytes in network order.
    //
    bytes: [16]u8,

    //
    // The zone scope text after the percent sign, borrowed from the
    // parsed input, empty when there was no percent sign.
    //
    scope: []const u8,
};

//
// Checks one scope byte for an IPv6 zone: letters, digits and the
// punctuation interface names use, refusing a second percent sign, spaces
// and controls, so the scope is one token a caller can pass onward.
//
pub fn is_scope_byte(byte: u8) bool {
    assert(byte <= 0xff);
    if (byte >= 'a') {
        if (byte <= 'z') {
            return true;
        }
    }
    if (byte >= 'A') {
        if (byte <= 'Z') {
            return true;
        }
    }
    if (byte >= '0') {
        if (byte <= '9') {
            return true;
        }
    }
    if (byte == '-') {
        return true;
    }
    if (byte == '.') {
        return true;
    }
    if (byte == ':') {
        return true;
    }
    return false;
}

//
// Returns the value of one hexadecimal digit byte, or null when the byte
// is not a hexadecimal digit, for IPv6 group parsing.
//
pub fn hex_digit_value(byte: u8) ?u32 {
    assert(byte <= 0xff);
    if (byte >= '0') {
        if (byte <= '9') {
            return byte - '0';
        }
    }
    if (byte >= 'a') {
        if (byte <= 'f') {
            return byte - 'a' + 10;
        }
    }
    if (byte >= 'A') {
        if (byte <= 'F') {
            return byte - 'A' + 10;
        }
    }
    return null;
}

//
// Parses one colon-separated side of an IPv6 address, the part before or
// after a double colon, into groups starting at group_index, and returns
// how many groups it held, counting an embedded dotted-decimal IPv4 tail
// as two groups. An empty side holds no groups. Returns null for an empty
// group, a group over four hexadecimal digits, a refused character, an
// embedded IPv4 part anywhere except the very end of the whole address,
// or more groups than the address can hold. allow_ipv4_tail tells whether
// this side ends the whole address and may therefore end in IPv4 text.
//
pub fn parse_ipv6_side(
    side: []const u8,
    groups: *[8]u16,
    group_index: u32,
    allow_ipv4_tail: bool,
) ?u32 {
    assert(side.len <= std.math.maxInt(u32));
    assert(group_index <= 8);
    if (side.len == 0) {
        return 0;
    }
    var count: u32 = 0;
    var position: u32 = 0;
    while (position < side.len) {
        var end: u32 = position;
        while (end < side.len) {
            if (side[end] == ':') {
                break;
            }
            end += 1;
        }
        const part: []const u8 = side[position..end];
        if (part.len == 0) {
            return null;
        }
        var holds_dot: bool = false;
        var scan: u32 = 0;
        while (scan < part.len) {
            if (part[scan] == '.') {
                holds_dot = true;
            }
            scan += 1;
        }
        if (holds_dot) {
            if (!allow_ipv4_tail) {
                return null;
            }
            if (end != side.len) {
                return null;
            }
            const tail = parse_ipv4(part) orelse {
                return null;
            };
            if (group_index + count + 2 > 8) {
                return null;
            }
            const high_group: u16 = (@as(u16, tail[0]) << 8) | tail[1];
            const low_group: u16 = (@as(u16, tail[2]) << 8) | tail[3];
            groups[group_index + count] = high_group;
            groups[group_index + count + 1] = low_group;
            count += 2;
        } else {
            if (part.len > 4) {
                return null;
            }
            var value: u32 = 0;
            var digit_index: u32 = 0;
            while (digit_index < part.len) {
                const digit = hex_digit_value(part[digit_index]) orelse {
                    return null;
                };
                value = value * 16 + digit;
                digit_index += 1;
            }
            if (group_index + count + 1 > 8) {
                return null;
            }
            groups[group_index + count] = @intCast(value);
            count += 1;
        }
        if (end == side.len) {
            position = end;
        } else {
            position = end + 1;
            if (position >= side.len) {
                return null;
            }
        }
    }
    assert(count <= 8);
    assert(group_index + count <= 8);
    return count;
}

//
// Parses IPv6 text in full syntax, including one double-colon run of zero
// groups, an embedded dotted-decimal IPv4 tail counting as two groups,
// and an optional percent-sign zone scope, into sixteen bytes and the
// scope text. Returns null for a second double colon, a single leading or
// trailing colon, a group over four hexadecimal digits, the wrong group
// count for the form used, an empty or refused scope, or text with no
// colon at all, matching the strictness of Node.js net.isIP, which
// accepts fe80::1%eth0 and ::ffff:1.2.3.4 and refuses 1::2::3, 12345::
// and a bare IPv4 address with a scope.
//
pub fn parse_ipv6_scoped(text: []const u8) ?Ipv6Address {
    assert(text.len <= std.math.maxInt(u32));
    if (text.len < 2) {
        return null;
    }
    var address_text: []const u8 = text;
    var scope: []const u8 = "";
    var percent_index: ?u32 = null;
    var scan: u32 = 0;
    while (scan < text.len) {
        if (text[scan] == '%') {
            if (percent_index != null) {
                return null;
            }
            percent_index = scan;
        }
        scan += 1;
    }
    if (percent_index) |split| {
        address_text = text[0..split];
        scope = text[split + 1 ..];
        if (scope.len == 0) {
            return null;
        }
        var scope_index: u32 = 0;
        while (scope_index < scope.len) {
            if (!is_scope_byte(scope[scope_index])) {
                return null;
            }
            scope_index += 1;
        }
    }
    if (address_text.len < 2) {
        return null;
    }
    var holds_colon: bool = false;
    scan = 0;
    while (scan < address_text.len) {
        if (address_text[scan] == ':') {
            holds_colon = true;
        }
        scan += 1;
    }
    if (!holds_colon) {
        return null;
    }
    var double_colon: ?u32 = null;
    scan = 0;
    while (scan + 1 < address_text.len) {
        if (address_text[scan] == ':') {
            if (address_text[scan + 1] == ':') {
                if (double_colon != null) {
                    return null;
                }
                double_colon = scan;
                scan += 1;
            }
        }
        scan += 1;
    }
    var groups: [8]u16 = [_]u16{0} ** 8;
    if (double_colon) |split| {
        const head: []const u8 = address_text[0..split];
        const tail: []const u8 = address_text[split + 2 ..];
        const head_count = parse_ipv6_side(head, &groups, 0, false) orelse {
            return null;
        };
        var tail_groups: [8]u16 = [_]u16{0} ** 8;
        const tail_count = parse_ipv6_side(tail, &tail_groups, 0, true) orelse {
            return null;
        };
        if (head_count + tail_count >= 8) {
            return null;
        }
        var tail_index: u32 = 0;
        while (tail_index < tail_count) {
            groups[8 - tail_count + tail_index] = tail_groups[tail_index];
            tail_index += 1;
        }
    } else {
        const count = parse_ipv6_side(address_text, &groups, 0, true) orelse {
            return null;
        };
        if (count != 8) {
            return null;
        }
    }
    var address: Ipv6Address = .{
        .bytes = [_]u8{0} ** 16,
        .scope = scope,
    };
    var group_index: u32 = 0;
    while (group_index < 8) {
        address.bytes[group_index * 2] = @intCast(groups[group_index] >> 8);
        address.bytes[group_index * 2 + 1] = @intCast(groups[group_index] & 0xff);
        group_index += 1;
    }
    assert(group_index == 8);
    assert(address.bytes.len == 16);
    return address;
}

//
// Parses IPv6 text into sixteen address bytes, dropping any zone scope,
// or null for every form parse_ipv6_scoped refuses. Callers that need the
// scope use parse_ipv6_scoped instead.
//
pub fn parse_ipv6(text: []const u8) ?[16]u8 {
    assert(text.len <= std.math.maxInt(u32));
    const parsed = parse_ipv6_scoped(text) orelse {
        return null;
    };
    assert(parsed.bytes.len == 16);
    assert(parsed.scope.len <= text.len);
    return parsed.bytes;
}

//
// Reports whether text is an IP address and which family, returning 4 for
// IPv4 text, 6 for IPv6 text and 0 for anything else, with the strictness
// of Node.js net.isIP: leading zeros, short forms and stray characters
// are refused, and an IPv6 zone scope is accepted. The node:dns layer
// uses this to decide whether a lookup argument is already an address.
//
pub fn is_ip(text: []const u8) u32 {
    assert(text.len <= std.math.maxInt(u32));
    if (parse_ipv4(text) != null) {
        return 4;
    }
    if (parse_ipv6(text) != null) {
        return 6;
    }
    return 0;
}

//
// Appends text to out at the position position points to and advances it,
// returning false when out cannot hold the addition, so the formatting
// functions below build their result with one bounds check per piece.
//
pub fn append_text(out: []u8, position: *u32, text: []const u8) bool {
    assert(position.* <= out.len);
    assert(text.len <= std.math.maxInt(u32));
    if (position.* + text.len > out.len) {
        return false;
    }
    var index: u32 = 0;
    while (index < text.len) {
        out[position.*] = text[index];
        position.* += 1;
        index += 1;
    }
    assert(position.* <= out.len);
    return true;
}

//
// Appends the decimal form of value to out at the position position points
// to, returning false when out cannot hold it, for address formatting
// where each part is at most 255 and the scratch buffer is sized for it.
//
pub fn append_decimal(out: []u8, position: *u32, value: u32) bool {
    assert(position.* <= out.len);
    assert(value <= 999);
    var digits: [3]u8 = [_]u8{0} ** 3;
    var digit_count: u32 = 0;
    var remaining: u32 = value;
    if (remaining == 0) {
        digits[0] = '0';
        digit_count = 1;
    }
    while (remaining > 0) {
        digits[digit_count] = @intCast('0' + remaining % 10);
        digit_count += 1;
        remaining = @divFloor(remaining, 10);
    }
    var index: u32 = digit_count;
    while (index > 0) {
        index -= 1;
        const piece: []const u8 = digits[index .. index + 1];
        if (!append_text(out, position, piece)) {
            return false;
        }
    }
    assert(position.* <= out.len);
    return true;
}

//
// Formats four address bytes as dotted-decimal text into out and returns
// the slice, or null when out cannot hold it. Fifteen bytes always fit
// the longest form, so a caller buffer of that size never fails.
//
pub fn format_ipv4(address: [4]u8, out: []u8) ?[]u8 {
    assert(address.len == 4);
    assert(out.len <= std.math.maxInt(u32));
    var position: u32 = 0;
    var part_index: u32 = 0;
    while (part_index < 4) {
        if (part_index > 0) {
            if (!append_text(out, &position, ".")) {
                return null;
            }
        }
        if (!append_decimal(out, &position, address[part_index])) {
            return null;
        }
        part_index += 1;
    }
    assert(position >= 7);
    assert(position <= out.len);
    return out[0..position];
}

//
// Appends one IPv6 group in lowercase hexadecimal without leading zeros
// to out at the position position points to, returning false when out
// cannot hold it, matching the group form address text uses.
//
pub fn append_hex_group(out: []u8, position: *u32, value: u16) bool {
    assert(position.* <= out.len);
    assert(value <= 0xffff);
    const digits: []const u8 = "0123456789abcdef";
    var nibbles: [4]u8 = [_]u8{0} ** 4;
    var nibble_count: u32 = 0;
    var remaining: u32 = value;
    if (remaining == 0) {
        nibbles[0] = '0';
        nibble_count = 1;
    }
    while (remaining > 0) {
        nibbles[nibble_count] = digits[remaining % 16];
        nibble_count += 1;
        remaining = @divFloor(remaining, 16);
    }
    var index: u32 = nibble_count;
    while (index > 0) {
        index -= 1;
        const piece: []const u8 = nibbles[index .. index + 1];
        if (!append_text(out, position, piece)) {
            return false;
        }
    }
    assert(position.* <= out.len);
    return true;
}

//
// Formats sixteen address bytes as IPv6 text into out and returns the
// slice, or null when out cannot hold it. The longest run of two or more
// zero groups, the first such run when runs tie, becomes a double colon,
// groups are lowercase hexadecimal without leading zeros, and the mapped
// and compatible forms with an embedded IPv4 tail print that tail in
// dotted decimal, as the system address formatter Node.js results pass
// through prints them. Forty-five bytes always fit the longest form.
//
pub fn format_ipv6(address: [16]u8, out: []u8) ?[]u8 {
    assert(address.len == 16);
    assert(out.len <= std.math.maxInt(u32));
    var groups: [8]u16 = [_]u16{0} ** 8;
    var group_index: u32 = 0;
    while (group_index < 8) {
        const high: u16 = address[group_index * 2];
        const low: u16 = address[group_index * 2 + 1];
        groups[group_index] = (high << 8) | low;
        group_index += 1;
    }
    var leading_zeros: u32 = 0;
    while (leading_zeros < 6) {
        if (groups[leading_zeros] != 0) {
            break;
        }
        leading_zeros += 1;
    }
    var position: u32 = 0;
    if (leading_zeros == 5) {
        if (groups[5] == 0xffff) {
            if (!append_text(out, &position, "::ffff:")) {
                return null;
            }
            const tail: [4]u8 = .{
                address[12],
                address[13],
                address[14],
                address[15],
            };
            const tail_text = format_ipv4(tail, out[position..]) orelse {
                return null;
            };
            position += @intCast(tail_text.len);
            assert(position <= out.len);
            return out[0..position];
        }
    }
    if (leading_zeros == 6) {
        var is_loopback_or_unspecified: bool = false;
        if (groups[6] == 0) {
            if (groups[7] <= 1) {
                is_loopback_or_unspecified = true;
            }
        }
        if (!is_loopback_or_unspecified) {
            if (!append_text(out, &position, "::")) {
                return null;
            }
            const tail: [4]u8 = .{
                address[12],
                address[13],
                address[14],
                address[15],
            };
            const tail_text = format_ipv4(tail, out[position..]) orelse {
                return null;
            };
            position += @intCast(tail_text.len);
            assert(position <= out.len);
            return out[0..position];
        }
    }
    var best_start: u32 = 8;
    var best_length: u32 = 0;
    var run_start: u32 = 0;
    var index: u32 = 0;
    while (index <= 8) {
        var group_is_zero: bool = false;
        if (index < 8) {
            if (groups[index] == 0) {
                group_is_zero = true;
            }
        }
        if (group_is_zero) {
            if (index == 0) {
                run_start = 0;
            } else {
                if (groups[index - 1] != 0) {
                    run_start = index;
                }
            }
        } else {
            if (index > 0) {
                if (groups[index - 1] == 0) {
                    const run_length: u32 = index - run_start;
                    if (run_length > best_length) {
                        best_length = run_length;
                        best_start = run_start;
                    }
                }
            }
        }
        index += 1;
    }
    if (best_length < 2) {
        best_start = 8;
        best_length = 0;
    }
    index = 0;
    while (index < 8) {
        if (index == best_start) {
            if (!append_text(out, &position, "::")) {
                return null;
            }
            index += best_length;
            if (index >= 8) {
                break;
            }
            if (!append_hex_group(out, &position, groups[index])) {
                return null;
            }
            index += 1;
            continue;
        }
        if (position > 0) {
            if (out[position - 1] != ':') {
                if (!append_text(out, &position, ":")) {
                    return null;
                }
            }
        }
        if (!append_hex_group(out, &position, groups[index])) {
            return null;
        }
        index += 1;
    }
    if (best_start == 0) {
        if (best_length == 8) {
            assert(position == 2);
        }
    }
    assert(position >= 2);
    assert(position <= out.len);
    return out[0..position];
}

//
// Builds the reverse lookup name for address text into out: dotted parts
// reversed under in-addr.arpa for IPv4, and hexadecimal nibbles reversed
// under ip6.arpa for IPv6, the names a PTR query asks about. Returns null
// when the text is not a strict address of either family, when an IPv6
// scope is present, since a scoped address has no reverse name, or when
// out cannot hold the name. Seventy-three bytes fit the longest form.
//
pub fn reverse_name(ip_text: []const u8, out: []u8) ?[]u8 {
    assert(ip_text.len <= std.math.maxInt(u32));
    assert(out.len <= std.math.maxInt(u32));
    var position: u32 = 0;
    if (parse_ipv4(ip_text)) |address| {
        var part_index: u32 = 4;
        while (part_index > 0) {
            part_index -= 1;
            if (!append_decimal(out, &position, address[part_index])) {
                return null;
            }
            if (!append_text(out, &position, ".")) {
                return null;
            }
        }
        if (!append_text(out, &position, "in-addr.arpa")) {
            return null;
        }
        assert(position <= out.len);
        return out[0..position];
    }
    const parsed = parse_ipv6_scoped(ip_text) orelse {
        return null;
    };
    if (parsed.scope.len > 0) {
        return null;
    }
    const digits: []const u8 = "0123456789abcdef";
    var byte_index: u32 = 16;
    while (byte_index > 0) {
        byte_index -= 1;
        const byte: u8 = parsed.bytes[byte_index];
        const low_piece: []const u8 = digits[byte & 0x0f .. (byte & 0x0f) + 1];
        const high_piece: []const u8 = digits[byte >> 4 .. (byte >> 4) + 1];
        if (!append_text(out, &position, low_piece)) {
            return null;
        }
        if (!append_text(out, &position, ".")) {
            return null;
        }
        if (!append_text(out, &position, high_piece)) {
            return null;
        }
        if (!append_text(out, &position, ".")) {
            return null;
        }
    }
    if (!append_text(out, &position, "ip6.arpa")) {
        return null;
    }
    assert(position == 72);
    assert(position <= out.len);
    return out[0..position];
}

//
// Holds one nameserver address read from resolv.conf text or one address
// read from hosts file text, in a fixed buffer with its family, so both
// file readers below share one result form. Sixty-four bytes hold the
// longest IPv6 text with a scope an interface name would carry; a longer
// token is skipped by the readers rather than cut short.
//
pub const AddressText = struct {
    //
    // The address text as written in the file, in the first length bytes.
    //
    buffer: [64]u8 = [_]u8{0} ** 64,

    //
    // The length of the address text in buffer.
    //
    length: u32 = 0,

    //
    // The address family, 4 for IPv4 text and 6 for IPv6 text.
    //
    family: u32 = 0,

    //
    // Returns the address text without slicing the buffer.
    //
    pub fn text(entry: *const AddressText) []const u8 {
        assert(entry.length <= entry.buffer.len);
        assert(entry.family == 4 or entry.family == 6);
        return entry.buffer[0..entry.length];
    }
};

//
// Returns the next whitespace-separated token in line at or after the
// position position points to, advancing it past the token, or null when
// only whitespace remains. Spaces, tabs and carriage returns separate
// tokens, covering the line endings both configuration files arrive with.
//
pub fn next_token(line: []const u8, position: *u32) ?[]const u8 {
    assert(position.* <= line.len);
    assert(line.len <= std.math.maxInt(u32));
    while (position.* < line.len) {
        const byte: u8 = line[position.*];
        var is_space: bool = false;
        if (byte == ' ') {
            is_space = true;
        }
        if (byte == '\t') {
            is_space = true;
        }
        if (byte == '\r') {
            is_space = true;
        }
        if (!is_space) {
            break;
        }
        position.* += 1;
    }
    if (position.* >= line.len) {
        return null;
    }
    const start: u32 = position.*;
    while (position.* < line.len) {
        const byte: u8 = line[position.*];
        if (byte == ' ') {
            break;
        }
        if (byte == '\t') {
            break;
        }
        if (byte == '\r') {
            break;
        }
        position.* += 1;
    }
    assert(position.* > start);
    assert(position.* <= line.len);
    return line[start..position.*];
}

//
// Returns line cut at the first comment character in comment_chars, so a
// reader tokenizes only the part of a line before its comment. A comment
// character inside a token cuts there too, matching how the system
// readers of these files treat a comment mark anywhere on the line.
//
pub fn strip_comment(line: []const u8, comment_chars: []const u8) []const u8 {
    assert(line.len <= std.math.maxInt(u32));
    assert(comment_chars.len >= 1);
    var index: u32 = 0;
    while (index < line.len) {
        var comment_index: u32 = 0;
        while (comment_index < comment_chars.len) {
            if (line[index] == comment_chars[comment_index]) {
                return line[0..index];
            }
            comment_index += 1;
        }
        index += 1;
    }
    assert(index == line.len);
    return line;
}

//
// Copies address text into entry with its family after checking the text
// is a strict address that fits the entry buffer, returning whether it
// was stored. Both file readers use this so a line naming a hostname
// where an address belongs contributes no entry.
//
pub fn store_address_text(entry: *AddressText, address_text: []const u8) bool {
    assert(address_text.len <= std.math.maxInt(u32));
    assert(entry.buffer.len == 64);
    const family: u32 = is_ip(address_text);
    if (family == 0) {
        return false;
    }
    if (address_text.len > entry.buffer.len) {
        return false;
    }
    var index: u32 = 0;
    while (index < address_text.len) {
        entry.buffer[index] = address_text[index];
        index += 1;
    }
    entry.length = @intCast(address_text.len);
    entry.family = family;
    assert(entry.length == address_text.len);
    assert(entry.family == 4 or entry.family == 6);
    return true;
}

//
// Reads nameserver addresses from resolv.conf text into servers in file
// order and returns how many were stored, at most the array length.
// Lines whose first token is nameserver contribute their second token
// when it is a strict IP address, with an IPv6 scope kept as written;
// other directives, comment text after a hash or semicolon, blank lines
// and lines with a missing or invalid address contribute no entry.
// Duplicates are kept in order, as the system resolver reads the file,
// and the node:dns layer reports the stored list from getServers.
//
pub fn parse_resolv_conf(text: []const u8, servers: []AddressText) u32 {
    assert(text.len <= std.math.maxInt(u32));
    assert(servers.len <= std.math.maxInt(u32));
    var stored: u32 = 0;
    var line_start: u32 = 0;
    while (line_start <= text.len) {
        var line_end: u32 = line_start;
        while (line_end < text.len) {
            if (text[line_end] == '\n') {
                break;
            }
            line_end += 1;
        }
        const raw_line: []const u8 = text[line_start..line_end];
        const line: []const u8 = strip_comment(raw_line, "#;");
        var position: u32 = 0;
        const directive = next_token(line, &position);
        if (directive) |directive_text| {
            if (std.mem.eql(u8, directive_text, "nameserver")) {
                const address_token = next_token(line, &position);
                if (address_token) |address_text| {
                    if (stored < servers.len) {
                        if (store_address_text(&servers[stored], address_text)) {
                            stored += 1;
                        }
                    }
                }
            }
        }
        if (line_end >= text.len) {
            break;
        }
        line_start = line_end + 1;
    }
    assert(stored <= servers.len);
    return stored;
}

//
// Checks whether a hosts file name token matches the hostname being
// looked up, ignoring letter case and one trailing dot on either side,
// because hosts entries and lookup names both arrive in either form.
//
pub fn hosts_name_matches(token: []const u8, hostname: []const u8) bool {
    assert(token.len <= std.math.maxInt(u32));
    assert(hostname.len <= std.math.maxInt(u32));
    var token_text: []const u8 = token;
    var hostname_text: []const u8 = hostname;
    if (token_text.len > 1) {
        if (token_text[token_text.len - 1] == '.') {
            token_text = token_text[0 .. token_text.len - 1];
        }
    }
    if (hostname_text.len > 1) {
        if (hostname_text[hostname_text.len - 1] == '.') {
            hostname_text = hostname_text[0 .. hostname_text.len - 1];
        }
    }
    if (token_text.len != hostname_text.len) {
        return false;
    }
    const matches: bool = std.ascii.eqlIgnoreCase(token_text, hostname_text);
    if (matches) {
        assert(token_text.len == hostname_text.len);
    }
    return matches;
}

//
// Reads addresses for hostname from hosts file text into out in file
// order and returns how many were stored, at most the array length. Each
// line holds an address token followed by one or more name tokens, with
// comment text after a hash ignored; a line contributes its address once
// when any name token matches the hostname ignoring case and one trailing
// dot, the address is a strict IP address, and its family matches
// family_filter, where 0 accepts either family and any other value
// besides 4 and 6 matches no line. The node:dns layer consults this
// before asking a server, as the system lookup order does.
//
pub fn parse_hosts(
    text: []const u8,
    hostname: []const u8,
    family_filter: u32,
    out: []AddressText,
) u32 {
    assert(text.len <= std.math.maxInt(u32));
    assert(hostname.len <= std.math.maxInt(u32));
    assert(out.len <= std.math.maxInt(u32));
    if (hostname.len == 0) {
        return 0;
    }
    var filter_valid: bool = false;
    if (family_filter == 0) {
        filter_valid = true;
    }
    if (family_filter == 4) {
        filter_valid = true;
    }
    if (family_filter == 6) {
        filter_valid = true;
    }
    if (!filter_valid) {
        return 0;
    }
    var stored: u32 = 0;
    var line_start: u32 = 0;
    while (line_start <= text.len) {
        var line_end: u32 = line_start;
        while (line_end < text.len) {
            if (text[line_end] == '\n') {
                break;
            }
            line_end += 1;
        }
        const raw_line: []const u8 = text[line_start..line_end];
        const line: []const u8 = strip_comment(raw_line, "#");
        var position: u32 = 0;
        const address_token = next_token(line, &position);
        if (address_token) |address_text| {
            const family: u32 = is_ip(address_text);
            var family_matches: bool = false;
            if (family != 0) {
                if (family_filter == 0) {
                    family_matches = true;
                }
                if (family_filter == family) {
                    family_matches = true;
                }
            }
            if (family_matches) {
                var name_matches: bool = false;
                while (next_token(line, &position)) |name_token| {
                    if (hosts_name_matches(name_token, hostname)) {
                        name_matches = true;
                    }
                }
                if (name_matches) {
                    if (stored < out.len) {
                        if (store_address_text(&out[stored], address_text)) {
                            stored += 1;
                        }
                    }
                }
            }
        }
        if (line_end >= text.len) {
            break;
        }
        line_start = line_end + 1;
    }
    assert(stored <= out.len);
    return stored;
}

//
// Returns the record type name node:dns uses for a numeric type, such as
// A or MX, or null for a type this file does not name. The node:dns layer
// reports these names in resolveAny results, where each record carries
// its type as a string.
//
pub fn record_type_name(record_type: u16) ?[]const u8 {
    assert(record_type <= 0xffff);
    if (record_type == RecordType.A) {
        return "A";
    }
    if (record_type == RecordType.NS) {
        return "NS";
    }
    if (record_type == RecordType.CNAME) {
        return "CNAME";
    }
    if (record_type == RecordType.SOA) {
        return "SOA";
    }
    if (record_type == RecordType.PTR) {
        return "PTR";
    }
    if (record_type == RecordType.MX) {
        return "MX";
    }
    if (record_type == RecordType.TXT) {
        return "TXT";
    }
    if (record_type == RecordType.AAAA) {
        return "AAAA";
    }
    if (record_type == RecordType.SRV) {
        return "SRV";
    }
    if (record_type == RecordType.NAPTR) {
        return "NAPTR";
    }
    if (record_type == RecordType.OPT) {
        return "OPT";
    }
    if (record_type == RecordType.TLSA) {
        return "TLSA";
    }
    if (record_type == RecordType.CAA) {
        return "CAA";
    }
    if (record_type == RecordType.ANY) {
        return "ANY";
    }
    assert(record_type != RecordType.A);
    return null;
}

//
// Returns the numeric record type for a type name node:dns accepts, such
// as A or MX, matching without regard to letter case, or null for a name
// this file does not know. The node:dns layer validates a resolve rrtype
// argument through this before building a query.
//
pub fn record_type_from_name(name: []const u8) ?u16 {
    assert(name.len <= std.math.maxInt(u32));
    if (name.len == 0) {
        return null;
    }
    const names: []const []const u8 = &.{
        "A",
        "NS",
        "CNAME",
        "SOA",
        "PTR",
        "MX",
        "TXT",
        "AAAA",
        "SRV",
        "NAPTR",
        "OPT",
        "TLSA",
        "CAA",
        "ANY",
    };
    const values: []const u16 = &.{
        RecordType.A,
        RecordType.NS,
        RecordType.CNAME,
        RecordType.SOA,
        RecordType.PTR,
        RecordType.MX,
        RecordType.TXT,
        RecordType.AAAA,
        RecordType.SRV,
        RecordType.NAPTR,
        RecordType.OPT,
        RecordType.TLSA,
        RecordType.CAA,
        RecordType.ANY,
    };
    assert(names.len == values.len);
    var index: u32 = 0;
    while (index < names.len) {
        if (std.ascii.eqlIgnoreCase(name, names[index])) {
            return values[index];
        }
        index += 1;
    }
    assert(index == names.len);
    return null;
}

test {
    _ = @import("node-dns-core.test.zig");
}
