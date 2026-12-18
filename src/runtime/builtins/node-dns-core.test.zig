//
// Tests node-dns-core.zig: query building and name validation, response
// parsing over packets assembled byte by byte here, including compressed
// names, pointer chains and loops, truncation, malformed sections and
// caller-array overflow, decoding of every record type the core handles,
// strict IPv4 and IPv6 text parsing against the forms Node.js net.isIP
// accepts and refuses, address formatting, reverse names, and reading
// resolv.conf and hosts file text.
//
const std = @import("std");
const core = @import("node-dns-core.zig");

const assert = std.debug.assert;
const testing = std.testing;

//
// Holds a packet under construction in a fixed buffer, so a test lays out
// header, question and records in wire order and then hands the filled
// slice to the parser. Offsets a test points compression pointers at are
// the positions its own layout produced, starting with the question name
// at offset 12.
//
const Packet = struct {
    //
    // The packet bytes in the first length positions.
    //
    buffer: [2048]u8 = [_]u8{0} ** 2048,

    //
    // The count of bytes written so far.
    //
    length: u32 = 0,

    //
    // Returns the written bytes as the message slice a parser reads.
    //
    pub fn bytes(packet: *const Packet) []const u8 {
        assert(packet.length <= packet.buffer.len);
        assert(packet.length >= 0);
        return packet.buffer[0..packet.length];
    }
};

//
// Appends one byte to the packet under construction.
//
fn append_byte(packet: *Packet, byte: u8) void {
    assert(packet.length < packet.buffer.len);
    assert(byte <= 0xff);
    packet.buffer[packet.length] = byte;
    packet.length += 1;
    assert(packet.length <= packet.buffer.len);
}

//
// Appends a byte slice to the packet under construction.
//
fn append_bytes(packet: *Packet, data: []const u8) void {
    assert(packet.length + data.len <= packet.buffer.len);
    assert(data.len <= std.math.maxInt(u32));
    var index: u32 = 0;
    while (index < data.len) {
        append_byte(packet, data[index]);
        index += 1;
    }
    assert(index == data.len);
}

//
// Appends a two-byte big-endian integer to the packet.
//
fn append_u16(packet: *Packet, value: u16) void {
    assert(packet.length + 2 <= packet.buffer.len);
    assert(value <= 0xffff);
    append_byte(packet, @intCast(value >> 8));
    append_byte(packet, @intCast(value & 0xff));
    assert(packet.length >= 2);
}

//
// Appends a four-byte big-endian integer to the packet.
//
fn append_u32(packet: *Packet, value: u32) void {
    assert(packet.length + 4 <= packet.buffer.len);
    assert(value <= 0xffffffff);
    append_byte(packet, @intCast(value >> 24));
    append_byte(packet, @intCast((value >> 16) & 0xff));
    append_byte(packet, @intCast((value >> 8) & 0xff));
    append_byte(packet, @intCast(value & 0xff));
    assert(packet.length >= 4);
}

//
// Appends dotted name text to the packet in wire label form without
// compression, so a test writes a question name or a record name a
// pointer later refers back to. The root name is a single dot.
//
fn append_name(packet: *Packet, name: []const u8) void {
    assert(name.len >= 1);
    assert(packet.length + name.len + 2 <= packet.buffer.len);
    if (std.mem.eql(u8, name, ".")) {
        append_byte(packet, 0);
        return;
    }
    var label_start: u32 = 0;
    var index: u32 = 0;
    while (index <= name.len) {
        var at_boundary: bool = false;
        if (index == name.len) {
            at_boundary = true;
        }
        if (index < name.len) {
            if (name[index] == '.') {
                at_boundary = true;
            }
        }
        if (at_boundary) {
            const label_length: u32 = index - label_start;
            assert(label_length >= 1);
            assert(label_length <= 63);
            append_byte(packet, @intCast(label_length));
            append_bytes(packet, name[label_start..index]);
            label_start = index + 1;
        }
        index += 1;
    }
    append_byte(packet, 0);
    assert(packet.length >= 2);
}

//
// Appends a compression pointer to the given message offset.
//
fn append_pointer(packet: *Packet, offset: u32) void {
    assert(offset < 0x4000);
    assert(packet.length + 2 <= packet.buffer.len);
    append_u16(packet, @intCast(0xc000 | offset));
    assert(packet.length >= 2);
}

//
// Appends a message header with the given identifier, flags and section
// counts, in the order RFC 1035 section 4.1.1 defines.
//
fn append_header(
    packet: *Packet,
    id: u16,
    flags: u16,
    questions: u16,
    answers: u16,
    authority: u16,
    additional: u16,
) void {
    assert(packet.length == 0);
    assert(questions <= 0xffff);
    append_u16(packet, id);
    append_u16(packet, flags);
    append_u16(packet, questions);
    append_u16(packet, answers);
    append_u16(packet, authority);
    append_u16(packet, additional);
    assert(packet.length == 12);
}

//
// Appends one question for name and qtype in class IN, placing the name
// at offset 12 when it follows the header, where answer pointers in the
// tests point.
//
fn append_question(packet: *Packet, name: []const u8, qtype: u16) void {
    assert(name.len >= 1);
    assert(qtype >= 1);
    append_name(packet, name);
    append_u16(packet, qtype);
    append_u16(packet, core.class_in);
    assert(packet.length > 12);
}

//
// Starts a record whose owner name is a compression pointer to offset 12,
// the question name, writing type, class, time to live and a placeholder
// data length, and returns the placeholder position so end_record can
// fill the length once the data is appended. Writing the data after the
// placeholder lets a test embed compression pointers inside it at their
// true message offsets.
//
fn begin_pointer_record(packet: *Packet, record_type: u16, ttl: u32) u32 {
    assert(record_type >= 1);
    assert(packet.length > 12);
    append_pointer(packet, 12);
    append_u16(packet, record_type);
    append_u16(packet, core.class_in);
    append_u32(packet, ttl);
    const length_position: u32 = packet.length;
    append_u16(packet, 0);
    assert(packet.length == length_position + 2);
    return length_position;
}

//
// Fills the data length placeholder begin_pointer_record left, counting
// the bytes appended since, so the record declares its true data length.
//
fn end_record(packet: *Packet, length_position: u32) void {
    assert(length_position + 2 <= packet.length);
    assert(packet.length - length_position - 2 <= 0xffff);
    const data_length: u16 = @intCast(packet.length - length_position - 2);
    packet.buffer[length_position] = @intCast(data_length >> 8);
    packet.buffer[length_position + 1] = @intCast(data_length & 0xff);
    assert(core.read_u16(packet.bytes(), length_position) == data_length);
}

//
// Appends a complete record with a pointer owner name and the given raw
// data, for record types whose data holds no name needing a true offset.
//
fn append_pointer_record(
    packet: *Packet,
    record_type: u16,
    ttl: u32,
    data: []const u8,
) void {
    assert(record_type >= 1);
    assert(data.len <= 0xffff);
    const length_position: u32 = begin_pointer_record(packet, record_type, ttl);
    append_bytes(packet, data);
    end_record(packet, length_position);
    assert(packet.length > length_position);
}

//
// Parses packet expecting success and returns the outcome, so a test
// states the fields it checks without unwrapping the union each time.
//
fn expect_ok(packet: *const Packet, id: u16, answers: []core.Answer) core.ParseOk {
    assert(packet.length >= 12);
    assert(answers.len <= 64);
    const result: core.ParseResult = core.parse_response(packet.bytes(), id, answers);
    switch (result) {
        .ok => |ok| {
            assert(ok.answer_count <= answers.len);
            return ok;
        },
        .malformed => {
            unreachable;
        },
    }
}

//
// Parses packet expecting a malformed outcome, for the structural fault
// cases where no record may be reported.
//
fn expect_malformed(packet: *const Packet, id: u16) void {
    assert(packet.length <= packet.buffer.len);
    assert(id <= 0xffff);
    var answers: [8]core.Answer = [_]core.Answer{.{}} ** 8;
    const result: core.ParseResult = core.parse_response(packet.bytes(), id, &answers);
    switch (result) {
        .ok => {
            unreachable;
        },
        .malformed => {
            assert(packet.length <= 2048);
        },
    }
}

test "record type values and names round trip" {
    try testing.expectEqual(@as(u16, 1), core.RecordType.A);
    try testing.expectEqual(@as(u16, 2), core.RecordType.NS);
    try testing.expectEqual(@as(u16, 5), core.RecordType.CNAME);
    try testing.expectEqual(@as(u16, 6), core.RecordType.SOA);
    try testing.expectEqual(@as(u16, 12), core.RecordType.PTR);
    try testing.expectEqual(@as(u16, 15), core.RecordType.MX);
    try testing.expectEqual(@as(u16, 16), core.RecordType.TXT);
    try testing.expectEqual(@as(u16, 28), core.RecordType.AAAA);
    try testing.expectEqual(@as(u16, 33), core.RecordType.SRV);
    try testing.expectEqual(@as(u16, 35), core.RecordType.NAPTR);
    try testing.expectEqual(@as(u16, 41), core.RecordType.OPT);
    try testing.expectEqual(@as(u16, 52), core.RecordType.TLSA);
    try testing.expectEqual(@as(u16, 257), core.RecordType.CAA);
    try testing.expectEqual(@as(u16, 255), core.RecordType.ANY);
    try testing.expectEqual(core.RecordType.a, @as(core.RecordType, @enumFromInt(1)));
    try testing.expectEqualStrings("MX", core.record_type_name(15).?);
    try testing.expectEqualStrings("CAA", core.record_type_name(257).?);
    try testing.expect(core.record_type_name(99) == null);
    try testing.expectEqual(@as(?u16, 28), core.record_type_from_name("aaaa"));
    try testing.expectEqual(@as(?u16, 33), core.record_type_from_name("Srv"));
    try testing.expect(core.record_type_from_name("BOGUS") == null);
    try testing.expect(core.record_type_from_name("") == null);
}

test "build_query writes header and question with recursion desired" {
    var buffer: [512]u8 = [_]u8{0} ** 512;
    const length = core.build_query(&buffer, 0x1234, "example.com", core.RecordType.A, true).?;
    const expected: []const u8 = &.{
        0x12, 0x34, 0x01, 0x00, 0x00, 0x01, 0x00, 0x00,
        0x00, 0x00, 0x00, 0x00, 7,    'e',  'x',  'a',
        'm',  'p',  'l',  'e',  3,    'c',  'o',  'm',
        0,    0,    1,    0,    1,
    };
    try testing.expectEqual(expected.len, length);
    try testing.expectEqualSlices(u8, expected, buffer[0..length]);
}

test "build_query without recursion and with trailing dot and root" {
    var buffer: [512]u8 = [_]u8{0} ** 512;
    const plain = core.build_query(&buffer, 7, "example.com.", core.RecordType.AAAA, false).?;
    try testing.expectEqual(@as(u16, 0), core.read_u16(&buffer, 2));
    try testing.expectEqual(@as(u16, 28), core.read_u16(&buffer, @intCast(plain - 4)));
    const root = core.build_query(&buffer, 7, ".", core.RecordType.NS, true).?;
    try testing.expectEqual(@as(usize, 17), root);
    try testing.expectEqual(@as(u8, 0), buffer[12]);
    const service = core.build_query(&buffer, 7, "_dmarc.example.com", 16, true);
    try testing.expect(service != null);
    const star = core.build_query(&buffer, 7, "*.example.com", 1, true);
    try testing.expect(star != null);
}

test "build_query refuses invalid names types and small buffers" {
    var buffer: [512]u8 = [_]u8{0} ** 512;
    const invalid: []const []const u8 = &.{
        "",
        ".example.com",
        "example..com",
        "example.com..",
        "exa mple.com",
        "example.com ",
        "..",
        "a..b",
    };
    for (invalid) |name| {
        try testing.expect(core.build_query(&buffer, 1, name, 1, true) == null);
    }
    var long_label: [70]u8 = [_]u8{'a'} ** 70;
    try testing.expect(core.build_query(&buffer, 1, long_label[0..64], 1, true) == null);
    try testing.expect(core.build_query(&buffer, 1, long_label[0..63], 1, true) != null);
    var long_name: [300]u8 = [_]u8{'b'} ** 300;
    var dot_index: u32 = 63;
    while (dot_index < 300) {
        long_name[dot_index] = '.';
        dot_index += 64;
    }
    try testing.expect(core.build_query(&buffer, 1, long_name[0..255], 1, true) == null);
    try testing.expect(core.build_query(&buffer, 1, "example.com", 0, true) == null);
    var tiny: [16]u8 = [_]u8{0} ** 16;
    try testing.expect(core.build_query(&tiny, 1, "example.com", 1, true) == null);
    var exact: [29]u8 = [_]u8{0} ** 29;
    try testing.expectEqual(
        @as(?usize, 29),
        core.build_query(&exact, 1, "example.com", 1, true),
    );
}

test "parse_response reads a compressed A answer" {
    var packet: Packet = .{};
    append_header(&packet, 0x1234, 0x8180, 1, 1, 0, 0);
    append_question(&packet, "example.com", core.RecordType.A);
    append_pointer_record(&packet, core.RecordType.A, 300, &.{ 93, 184, 216, 34 });
    var answers: [4]core.Answer = [_]core.Answer{.{}} ** 4;
    const ok = expect_ok(&packet, 0x1234, &answers);
    try testing.expectEqual(@as(u32, 1), ok.answer_count);
    try testing.expectEqual(@as(u16, 0), ok.rcode);
    try testing.expect(!ok.truncated);
    try testing.expect(ok.recursion_available);
    try testing.expect(!ok.authoritative);
    try testing.expect(!ok.answers_overflow);
    try testing.expectEqualStrings("example.com", answers[0].name());
    try testing.expectEqual(@as(u16, 1), answers[0].record_type);
    try testing.expectEqual(@as(u16, 1), answers[0].record_class);
    try testing.expectEqual(@as(u32, 300), answers[0].ttl);
    const address = core.decode_a(packet.bytes(), &answers[0]).?;
    try testing.expectEqualSlices(u8, &.{ 93, 184, 216, 34 }, &address);
    var text_buffer: [64]u8 = [_]u8{0} ** 64;
    const text = core.format_ipv4(address, &text_buffer).?;
    try testing.expectEqualStrings("93.184.216.34", text);
}

test "parse_response reads AAAA and skips authority and OPT additional" {
    var packet: Packet = .{};
    append_header(&packet, 9, 0x8580, 1, 1, 1, 1);
    append_question(&packet, "example.com", core.RecordType.AAAA);
    const address_bytes: [16]u8 = .{
        0x26, 0x06, 0x28, 0x00, 0x02, 0x20, 0x00, 0x01,
        0x02, 0x48, 0x18, 0x93, 0x25, 0xc8, 0x19, 0x46,
    };
    append_pointer_record(&packet, core.RecordType.AAAA, 60, &address_bytes);
    const authority_at: u32 = begin_pointer_record(&packet, core.RecordType.NS, 3600);
    append_name(&packet, "ns1.example.com");
    end_record(&packet, authority_at);
    append_byte(&packet, 0);
    append_u16(&packet, core.RecordType.OPT);
    append_u16(&packet, 1232);
    append_u32(&packet, 0);
    append_u16(&packet, 0);
    var answers: [4]core.Answer = [_]core.Answer{.{}} ** 4;
    const ok = expect_ok(&packet, 9, &answers);
    try testing.expect(ok.authoritative);
    try testing.expectEqual(@as(u32, 1), ok.authority_count);
    try testing.expectEqual(@as(u32, 1), ok.additional_count);
    const address = core.decode_aaaa(packet.bytes(), &answers[0]).?;
    try testing.expectEqualSlices(u8, &address_bytes, &address);
    var text_buffer: [64]u8 = [_]u8{0} ** 64;
    const text = core.format_ipv6(address, &text_buffer).?;
    try testing.expectEqualStrings("2606:2800:220:1:248:1893:25c8:1946", text);
}

test "parse_response reports NXDOMAIN with SOA in authority" {
    var packet: Packet = .{};
    append_header(&packet, 3, 0x8183, 1, 0, 1, 0);
    append_question(&packet, "missing.example.com", core.RecordType.A);
    const soa_at: u32 = begin_pointer_record(&packet, core.RecordType.SOA, 60);
    append_name(&packet, "ns1.example.com");
    append_name(&packet, "hostmaster.example.com");
    append_u32(&packet, 2026121801);
    append_u32(&packet, 7200);
    append_u32(&packet, 3600);
    append_u32(&packet, 1209600);
    append_u32(&packet, 60);
    end_record(&packet, soa_at);
    var answers: [4]core.Answer = [_]core.Answer{.{}} ** 4;
    const ok = expect_ok(&packet, 3, &answers);
    try testing.expectEqual(@as(u16, 3), ok.rcode);
    try testing.expectEqual(core.rcode_name_error, ok.rcode);
    try testing.expectEqual(@as(u32, 0), ok.answer_count);
}

test "parse_response follows pointer chains and suffix pointers" {
    var packet: Packet = .{};
    append_header(&packet, 5, 0x8180, 1, 2, 0, 0);
    append_question(&packet, "www.example.com", core.RecordType.A);
    const first_record_at: u32 = packet.length;
    append_pointer_record(&packet, core.RecordType.A, 10, &.{ 1, 2, 3, 4 });
    const second_at: u32 = begin_pointer_record(&packet, core.RecordType.CNAME, 10);
    append_pointer(&packet, 16);
    end_record(&packet, second_at);
    _ = first_record_at;
    var answers: [4]core.Answer = [_]core.Answer{.{}} ** 4;
    const ok = expect_ok(&packet, 5, &answers);
    try testing.expectEqual(@as(u32, 2), ok.answer_count);
    var name_buffer: [256]u8 = [_]u8{0} ** 256;
    const target = core.decode_name_record(packet.bytes(), &answers[1], &name_buffer).?;
    try testing.expectEqualStrings("example.com", target);
    var chain_packet: Packet = .{};
    append_header(&chain_packet, 6, 0x8180, 1, 2, 0, 0);
    append_question(&chain_packet, "example.com", core.RecordType.A);
    const chain_first_at: u32 = chain_packet.length;
    append_pointer_record(&chain_packet, core.RecordType.A, 10, &.{ 1, 2, 3, 4 });
    append_pointer(&chain_packet, chain_first_at);
    append_u16(&chain_packet, core.RecordType.A);
    append_u16(&chain_packet, core.class_in);
    append_u32(&chain_packet, 10);
    append_u16(&chain_packet, 4);
    append_bytes(&chain_packet, &.{ 5, 6, 7, 8 });
    var chain_answers: [4]core.Answer = [_]core.Answer{.{}} ** 4;
    const chain_ok = expect_ok(&chain_packet, 6, &chain_answers);
    try testing.expectEqual(@as(u32, 2), chain_ok.answer_count);
    try testing.expectEqualStrings("example.com", chain_answers[1].name());
}

test "parse_response reports truncation with complete and cut records" {
    var packet: Packet = .{};
    append_header(&packet, 11, 0x8380, 1, 2, 0, 0);
    append_question(&packet, "example.com", core.RecordType.A);
    append_pointer_record(&packet, core.RecordType.A, 10, &.{ 1, 2, 3, 4 });
    append_pointer(&packet, 12);
    append_u16(&packet, core.RecordType.A);
    var answers: [4]core.Answer = [_]core.Answer{.{}} ** 4;
    const ok = expect_ok(&packet, 11, &answers);
    try testing.expect(ok.truncated);
    try testing.expectEqual(@as(u32, 1), ok.answer_count);
    var cut_packet: Packet = .{};
    append_header(&cut_packet, 12, 0x8380, 1, 1, 0, 0);
    append_byte(&cut_packet, 7);
    append_bytes(&cut_packet, "exa");
    var cut_answers: [4]core.Answer = [_]core.Answer{.{}} ** 4;
    const cut_ok = expect_ok(&cut_packet, 12, &cut_answers);
    try testing.expect(cut_ok.truncated);
    try testing.expectEqual(@as(u32, 0), cut_ok.answer_count);
}

test "parse_response refuses malformed messages" {
    var short_packet: Packet = .{};
    append_bytes(&short_packet, &.{ 0, 1, 0x81 });
    expect_malformed(&short_packet, 1);
    var packet: Packet = .{};
    append_header(&packet, 0x2222, 0x8180, 1, 0, 0, 0);
    append_question(&packet, "example.com", core.RecordType.A);
    expect_malformed(&packet, 0x3333);
    var query_packet: Packet = .{};
    append_header(&query_packet, 1, 0x0100, 1, 0, 0, 0);
    append_question(&query_packet, "example.com", core.RecordType.A);
    expect_malformed(&query_packet, 1);
    var overrun_packet: Packet = .{};
    append_header(&overrun_packet, 2, 0x8180, 1, 1, 0, 0);
    append_question(&overrun_packet, "example.com", core.RecordType.A);
    append_pointer(&overrun_packet, 12);
    append_u16(&overrun_packet, core.RecordType.A);
    append_u16(&overrun_packet, core.class_in);
    append_u32(&overrun_packet, 10);
    append_u16(&overrun_packet, 4);
    append_bytes(&overrun_packet, &.{ 1, 2 });
    expect_malformed(&overrun_packet, 2);
    var cut_question: Packet = .{};
    append_header(&cut_question, 4, 0x8180, 1, 0, 0, 0);
    append_byte(&cut_question, 7);
    append_bytes(&cut_question, "example");
    expect_malformed(&cut_question, 4);
}

test "parse_response refuses pointer loops and bad pointers" {
    var loop_packet: Packet = .{};
    append_header(&loop_packet, 1, 0x8180, 1, 1, 0, 0);
    append_question(&loop_packet, "example.com", core.RecordType.A);
    const loop_at: u32 = loop_packet.length;
    append_pointer(&loop_packet, loop_at);
    append_u16(&loop_packet, core.RecordType.A);
    append_u16(&loop_packet, core.class_in);
    append_u32(&loop_packet, 10);
    append_u16(&loop_packet, 4);
    append_bytes(&loop_packet, &.{ 1, 2, 3, 4 });
    expect_malformed(&loop_packet, 1);
    var outside_packet: Packet = .{};
    append_header(&outside_packet, 1, 0x8180, 1, 1, 0, 0);
    append_question(&outside_packet, "example.com", core.RecordType.A);
    append_pointer(&outside_packet, 900);
    append_u16(&outside_packet, core.RecordType.A);
    append_u16(&outside_packet, core.class_in);
    append_u32(&outside_packet, 10);
    append_u16(&outside_packet, 4);
    append_bytes(&outside_packet, &.{ 1, 2, 3, 4 });
    expect_malformed(&outside_packet, 1);
    var reserved_packet: Packet = .{};
    append_header(&reserved_packet, 1, 0x8180, 1, 1, 0, 0);
    append_question(&reserved_packet, "example.com", core.RecordType.A);
    append_byte(&reserved_packet, 0x40);
    append_byte(&reserved_packet, 0);
    append_u16(&reserved_packet, core.RecordType.A);
    append_u16(&reserved_packet, core.class_in);
    append_u32(&reserved_packet, 10);
    append_u16(&reserved_packet, 4);
    append_bytes(&reserved_packet, &.{ 1, 2, 3, 4 });
    expect_malformed(&reserved_packet, 1);
    var mutual_packet: Packet = .{};
    append_header(&mutual_packet, 1, 0x8180, 1, 1, 0, 0);
    append_question(&mutual_packet, "example.com", core.RecordType.A);
    const first_at: u32 = mutual_packet.length;
    append_pointer(&mutual_packet, first_at + 2);
    append_pointer(&mutual_packet, first_at);
    append_u16(&mutual_packet, core.RecordType.A);
    append_u16(&mutual_packet, core.class_in);
    append_u32(&mutual_packet, 10);
    append_u16(&mutual_packet, 4);
    append_bytes(&mutual_packet, &.{ 1, 2, 3, 4 });
    expect_malformed(&mutual_packet, 1);
}

test "parse_response reports overflow beyond the caller array" {
    var packet: Packet = .{};
    append_header(&packet, 8, 0x8180, 1, 3, 0, 0);
    append_question(&packet, "example.com", core.RecordType.A);
    append_pointer_record(&packet, core.RecordType.A, 10, &.{ 1, 1, 1, 1 });
    append_pointer_record(&packet, core.RecordType.A, 10, &.{ 2, 2, 2, 2 });
    append_pointer_record(&packet, core.RecordType.A, 10, &.{ 3, 3, 3, 3 });
    var answers: [2]core.Answer = [_]core.Answer{.{}} ** 2;
    const ok = expect_ok(&packet, 8, &answers);
    try testing.expectEqual(@as(u32, 2), ok.answer_count);
    try testing.expect(ok.answers_overflow);
    var no_answers: [0]core.Answer = .{};
    const none_ok = expect_ok(&packet, 8, &no_answers);
    try testing.expectEqual(@as(u32, 0), none_ok.answer_count);
    try testing.expect(none_ok.answers_overflow);
}

test "decode_name handles root suffix and small output" {
    var packet: Packet = .{};
    append_header(&packet, 1, 0x8180, 1, 0, 0, 0);
    append_question(&packet, "www.example.com", core.RecordType.A);
    append_byte(&packet, 0);
    var out: [256]u8 = [_]u8{0} ** 256;
    const suffix = core.decode_name(packet.bytes(), 16, &out).?;
    try testing.expectEqualStrings("example.com", suffix);
    const root_at: u32 = packet.length - 1;
    const root = core.decode_name(packet.bytes(), root_at, &out).?;
    try testing.expectEqualStrings(".", root);
    var tiny: [4]u8 = [_]u8{0} ** 4;
    try testing.expect(core.decode_name(packet.bytes(), 12, &tiny) == null);
    try testing.expect(core.decode_name(packet.bytes(), 9999, &out) == null);
    const skipped = core.skip_name(packet.bytes(), 12).?;
    try testing.expectEqual(@as(u32, 29), skipped);
}

test "decode_name_record reads NS CNAME and PTR and refuses others" {
    const types: []const u16 = &.{
        core.RecordType.NS,
        core.RecordType.CNAME,
        core.RecordType.PTR,
    };
    for (types) |record_type| {
        var packet: Packet = .{};
        append_header(&packet, 1, 0x8180, 1, 1, 0, 0);
        append_question(&packet, "example.com", record_type);
        const record_at: u32 = begin_pointer_record(&packet, record_type, 10);
        append_name(&packet, "target.example.net");
        end_record(&packet, record_at);
        var answers: [2]core.Answer = [_]core.Answer{.{}} ** 2;
        _ = expect_ok(&packet, 1, &answers);
        var out: [256]u8 = [_]u8{0} ** 256;
        const target = core.decode_name_record(packet.bytes(), &answers[0], &out).?;
        try testing.expectEqualStrings("target.example.net", target);
        try testing.expect(core.decode_mx(packet.bytes(), &answers[0]) == null);
    }
    var trailing_packet: Packet = .{};
    append_header(&trailing_packet, 1, 0x8180, 1, 1, 0, 0);
    append_question(&trailing_packet, "example.com", core.RecordType.CNAME);
    const trailing_at: u32 = begin_pointer_record(
        &trailing_packet,
        core.RecordType.CNAME,
        10,
    );
    append_name(&trailing_packet, "target.example.net");
    append_byte(&trailing_packet, 0);
    end_record(&trailing_packet, trailing_at);
    var trailing_answers: [2]core.Answer = [_]core.Answer{.{}} ** 2;
    _ = expect_ok(&trailing_packet, 1, &trailing_answers);
    var trailing_out: [256]u8 = [_]u8{0} ** 256;
    const refused = core.decode_name_record(
        trailing_packet.bytes(),
        &trailing_answers[0],
        &trailing_out,
    );
    try testing.expect(refused == null);
}

test "decode_mx reads priority and compressed exchange" {
    var packet: Packet = .{};
    append_header(&packet, 1, 0x8180, 1, 1, 0, 0);
    append_question(&packet, "example.com", core.RecordType.MX);
    const record_at: u32 = begin_pointer_record(&packet, core.RecordType.MX, 10);
    append_u16(&packet, 10);
    append_byte(&packet, 4);
    append_bytes(&packet, "mail");
    append_pointer(&packet, 12);
    end_record(&packet, record_at);
    var answers: [2]core.Answer = [_]core.Answer{.{}} ** 2;
    _ = expect_ok(&packet, 1, &answers);
    const record = core.decode_mx(packet.bytes(), &answers[0]).?;
    try testing.expectEqual(@as(u16, 10), record.priority);
    try testing.expectEqualStrings("mail.example.com", record.exchange());
}

test "decode_srv reads fields and root target" {
    var packet: Packet = .{};
    append_header(&packet, 1, 0x8180, 1, 2, 0, 0);
    append_question(&packet, "_sip._tcp.example.com", core.RecordType.SRV);
    const first_at: u32 = begin_pointer_record(&packet, core.RecordType.SRV, 10);
    append_u16(&packet, 10);
    append_u16(&packet, 60);
    append_u16(&packet, 5060);
    append_name(&packet, "sip.example.com");
    end_record(&packet, first_at);
    const second_at: u32 = begin_pointer_record(&packet, core.RecordType.SRV, 10);
    append_u16(&packet, 0);
    append_u16(&packet, 0);
    append_u16(&packet, 0);
    append_byte(&packet, 0);
    end_record(&packet, second_at);
    var answers: [4]core.Answer = [_]core.Answer{.{}} ** 4;
    _ = expect_ok(&packet, 1, &answers);
    const record = core.decode_srv(packet.bytes(), &answers[0]).?;
    try testing.expectEqual(@as(u16, 10), record.priority);
    try testing.expectEqual(@as(u16, 60), record.weight);
    try testing.expectEqual(@as(u16, 5060), record.port);
    try testing.expectEqualStrings("sip.example.com", record.name());
    const root_record = core.decode_srv(packet.bytes(), &answers[1]).?;
    try testing.expectEqualStrings(".", root_record.name());
}

test "decode_soa reads names and counters" {
    var packet: Packet = .{};
    append_header(&packet, 1, 0x8180, 1, 1, 0, 0);
    append_question(&packet, "example.com", core.RecordType.SOA);
    const record_at: u32 = begin_pointer_record(&packet, core.RecordType.SOA, 10);
    append_name(&packet, "ns1.example.com");
    append_name(&packet, "hostmaster.example.com");
    append_u32(&packet, 2026121801);
    append_u32(&packet, 7200);
    append_u32(&packet, 3600);
    append_u32(&packet, 1209600);
    append_u32(&packet, 300);
    end_record(&packet, record_at);
    var answers: [2]core.Answer = [_]core.Answer{.{}} ** 2;
    _ = expect_ok(&packet, 1, &answers);
    const record = core.decode_soa(packet.bytes(), &answers[0]).?;
    try testing.expectEqualStrings("ns1.example.com", record.nsname());
    try testing.expectEqualStrings("hostmaster.example.com", record.hostmaster());
    try testing.expectEqual(@as(u32, 2026121801), record.serial);
    try testing.expectEqual(@as(u32, 7200), record.refresh);
    try testing.expectEqual(@as(u32, 3600), record.retry);
    try testing.expectEqual(@as(u32, 1209600), record.expire);
    try testing.expectEqual(@as(u32, 300), record.minttl);
}

test "decode_txt walks chunks including an empty chunk" {
    var packet: Packet = .{};
    append_header(&packet, 1, 0x8180, 1, 2, 0, 0);
    append_question(&packet, "example.com", core.RecordType.TXT);
    append_pointer_record(
        &packet,
        core.RecordType.TXT,
        10,
        &.{ 5, 'h', 'e', 'l', 'l', 'o', 5, 'w', 'o', 'r', 'l', 'd' },
    );
    append_pointer_record(&packet, core.RecordType.TXT, 10, &.{0});
    var answers: [4]core.Answer = [_]core.Answer{.{}} ** 4;
    _ = expect_ok(&packet, 1, &answers);
    var iterator = core.decode_txt(packet.bytes(), &answers[0]).?;
    try testing.expectEqualStrings("hello", iterator.next().?);
    try testing.expectEqualStrings("world", iterator.next().?);
    try testing.expect(iterator.next() == null);
    var empty_iterator = core.decode_txt(packet.bytes(), &answers[1]).?;
    try testing.expectEqualStrings("", empty_iterator.next().?);
    try testing.expect(empty_iterator.next() == null);
}

test "decode_txt refuses overrun chunks and empty data" {
    var packet: Packet = .{};
    append_header(&packet, 1, 0x8180, 1, 2, 0, 0);
    append_question(&packet, "example.com", core.RecordType.TXT);
    append_pointer_record(&packet, core.RecordType.TXT, 10, &.{ 9, 'a', 'b' });
    append_pointer_record(&packet, core.RecordType.TXT, 10, &.{});
    var answers: [4]core.Answer = [_]core.Answer{.{}} ** 4;
    _ = expect_ok(&packet, 1, &answers);
    try testing.expect(core.decode_txt(packet.bytes(), &answers[0]) == null);
    try testing.expect(core.decode_txt(packet.bytes(), &answers[1]) == null);
}

test "decode_caa reads critical flag tag and value" {
    var packet: Packet = .{};
    append_header(&packet, 1, 0x8180, 1, 2, 0, 0);
    append_question(&packet, "example.com", core.RecordType.CAA);
    var first_data: [32]u8 = [_]u8{0} ** 32;
    first_data[0] = 0x80;
    first_data[1] = 5;
    @memcpy(first_data[2..7], "issue");
    @memcpy(first_data[7..22], "letsencrypt.org");
    append_pointer_record(&packet, core.RecordType.CAA, 10, first_data[0..22]);
    append_pointer_record(
        &packet,
        core.RecordType.CAA,
        10,
        &.{ 0, 5, 'i', 'o', 'd', 'e', 'f', 'm', 'a', 'i', 'l', 't', 'o', ':', 'a', '@', 'b' },
    );
    var answers: [4]core.Answer = [_]core.Answer{.{}} ** 4;
    _ = expect_ok(&packet, 1, &answers);
    const first = core.decode_caa(packet.bytes(), &answers[0]).?;
    try testing.expect(first.critical);
    try testing.expectEqualStrings("issue", first.tag());
    try testing.expectEqualStrings("letsencrypt.org", first.value);
    const second = core.decode_caa(packet.bytes(), &answers[1]).?;
    try testing.expect(!second.critical);
    try testing.expectEqualStrings("iodef", second.tag());
    try testing.expectEqualStrings("mailto:a@b", second.value);
}

test "decode_caa refuses bad tags" {
    var packet: Packet = .{};
    append_header(&packet, 1, 0x8180, 1, 3, 0, 0);
    append_question(&packet, "example.com", core.RecordType.CAA);
    append_pointer_record(&packet, core.RecordType.CAA, 10, &.{ 0, 0, 'x' });
    append_pointer_record(&packet, core.RecordType.CAA, 10, &.{ 0, 9, 'i', 's' });
    append_pointer_record(
        &packet,
        core.RecordType.CAA,
        10,
        &.{ 0, 3, 'i', '-', 's', 'v' },
    );
    var answers: [4]core.Answer = [_]core.Answer{.{}} ** 4;
    _ = expect_ok(&packet, 1, &answers);
    try testing.expect(core.decode_caa(packet.bytes(), &answers[0]) == null);
    try testing.expect(core.decode_caa(packet.bytes(), &answers[1]) == null);
    try testing.expect(core.decode_caa(packet.bytes(), &answers[2]) == null);
}

test "decode_naptr reads strings and replacement" {
    var packet: Packet = .{};
    append_header(&packet, 1, 0x8180, 1, 1, 0, 0);
    append_question(&packet, "example.com", core.RecordType.NAPTR);
    const record_at: u32 = begin_pointer_record(&packet, core.RecordType.NAPTR, 10);
    append_u16(&packet, 100);
    append_u16(&packet, 50);
    append_byte(&packet, 1);
    append_bytes(&packet, "s");
    append_byte(&packet, 7);
    append_bytes(&packet, "SIP+D2U");
    append_byte(&packet, 0);
    append_name(&packet, "_sip._udp.example.com");
    end_record(&packet, record_at);
    var answers: [2]core.Answer = [_]core.Answer{.{}} ** 2;
    _ = expect_ok(&packet, 1, &answers);
    const record = core.decode_naptr(packet.bytes(), &answers[0]).?;
    try testing.expectEqual(@as(u16, 100), record.order);
    try testing.expectEqual(@as(u16, 50), record.preference);
    try testing.expectEqualStrings("s", record.flags());
    try testing.expectEqualStrings("SIP+D2U", record.service());
    try testing.expectEqualStrings("", record.regexp());
    try testing.expectEqualStrings("_sip._udp.example.com", record.replacement());
}

test "decode_tlsa reads fixed bytes and data" {
    var packet: Packet = .{};
    append_header(&packet, 1, 0x8180, 1, 1, 0, 0);
    append_question(&packet, "_443._tcp.example.com", core.RecordType.TLSA);
    append_pointer_record(
        &packet,
        core.RecordType.TLSA,
        10,
        &.{ 3, 1, 1, 0xaa, 0xbb, 0xcc, 0xdd },
    );
    var answers: [2]core.Answer = [_]core.Answer{.{}} ** 2;
    _ = expect_ok(&packet, 1, &answers);
    const record = core.decode_tlsa(packet.bytes(), &answers[0]).?;
    try testing.expectEqual(@as(u8, 3), record.usage);
    try testing.expectEqual(@as(u8, 1), record.selector);
    try testing.expectEqual(@as(u8, 1), record.matching_type);
    try testing.expectEqualSlices(u8, &.{ 0xaa, 0xbb, 0xcc, 0xdd }, record.data);
}

test "address decoders refuse wrong type and wrong length" {
    var packet: Packet = .{};
    append_header(&packet, 1, 0x8180, 1, 3, 0, 0);
    append_question(&packet, "example.com", core.RecordType.A);
    append_pointer_record(&packet, core.RecordType.A, 10, &.{ 1, 2, 3 });
    append_pointer_record(&packet, core.RecordType.AAAA, 10, &.{ 1, 2, 3, 4 });
    append_pointer_record(&packet, core.RecordType.TXT, 10, &.{ 4, 1, 2, 3, 4 });
    var answers: [4]core.Answer = [_]core.Answer{.{}} ** 4;
    _ = expect_ok(&packet, 1, &answers);
    try testing.expect(core.decode_a(packet.bytes(), &answers[0]) == null);
    try testing.expect(core.decode_aaaa(packet.bytes(), &answers[1]) == null);
    try testing.expect(core.decode_a(packet.bytes(), &answers[2]) == null);
    try testing.expect(core.decode_tlsa(packet.bytes(), &answers[0]) == null);
}

test "parse_ipv4 accepts strict forms and refuses loose forms" {
    const valid: []const []const u8 = &.{
        "0.0.0.0",
        "255.255.255.255",
        "1.2.3.4",
        "192.168.0.1",
        "9.99.199.249",
    };
    for (valid) |text| {
        try testing.expect(core.parse_ipv4(text) != null);
        try testing.expectEqual(@as(u32, 4), core.is_ip(text));
    }
    const address = core.parse_ipv4("192.168.0.1").?;
    try testing.expectEqualSlices(u8, &.{ 192, 168, 0, 1 }, &address);
    const invalid: []const []const u8 = &.{
        "01.2.3.4",
        "1.2.3.04",
        "00.1.2.3",
        "1.2.3",
        "1.2.3.4.5",
        "256.1.1.1",
        "1.2.3.256",
        "1..2.3",
        ".1.2.3",
        "1.2.3.",
        " 1.2.3.4",
        "1.2.3.4 ",
        "+1.2.3.4",
        "-1.2.3.4",
        "1.2.3.4%eth0",
        "0x1.2.3.4",
        "1234.1.2.3",
        "",
        "1.2.3.a",
    };
    for (invalid) |text| {
        try testing.expect(core.parse_ipv4(text) == null);
    }
}

test "parse_ipv6 accepts full compressed scoped and embedded forms" {
    const unspecified = core.parse_ipv6("::").?;
    try testing.expectEqualSlices(u8, &([_]u8{0} ** 16), &unspecified);
    const loopback = core.parse_ipv6("::1").?;
    try testing.expectEqual(@as(u8, 1), loopback[15]);
    const full = core.parse_ipv6("2001:db8:85a3:0:0:8a2e:370:7334").?;
    try testing.expectEqual(@as(u8, 0x20), full[0]);
    try testing.expectEqual(@as(u8, 0x01), full[1]);
    try testing.expectEqual(@as(u8, 0x73), full[14]);
    try testing.expectEqual(@as(u8, 0x34), full[15]);
    const mapped = core.parse_ipv6("::ffff:192.0.2.1").?;
    try testing.expectEqual(@as(u8, 0xff), mapped[10]);
    try testing.expectEqual(@as(u8, 0xff), mapped[11]);
    try testing.expectEqualSlices(u8, &.{ 192, 0, 2, 1 }, mapped[12..16]);
    const head_tail = core.parse_ipv6("1:2:3:4:5:6:7::").?;
    try testing.expectEqual(@as(u8, 7), head_tail[13]);
    try testing.expectEqual(@as(u8, 0), head_tail[15]);
    const embedded = core.parse_ipv6("1:2:3:4:5:6:1.2.3.4").?;
    try testing.expectEqualSlices(u8, &.{ 1, 2, 3, 4 }, embedded[12..16]);
    const scoped = core.parse_ipv6_scoped("fe80::1%eth0").?;
    try testing.expectEqualStrings("eth0", scoped.scope);
    try testing.expectEqual(@as(u8, 0xfe), scoped.bytes[0]);
    try testing.expectEqual(@as(u8, 0x80), scoped.bytes[1]);
    const numeric_scope = core.parse_ipv6_scoped("fe80::1%12").?;
    try testing.expectEqualStrings("12", numeric_scope.scope);
    const unscoped = core.parse_ipv6_scoped("fe80::1").?;
    try testing.expectEqualStrings("", unscoped.scope);
    const upper = core.parse_ipv6("FE80::ABCD").?;
    try testing.expectEqual(@as(u8, 0xab), upper[14]);
    try testing.expectEqual(@as(u8, 0xcd), upper[15]);
}

test "parse_ipv6 refuses malformed forms" {
    const invalid: []const []const u8 = &.{
        "",
        ":",
        ":::",
        "1::2::3",
        "1:2:3:4:5:6:7",
        "1:2:3:4:5:6:7:8:9",
        "1:2:3:4:5:6:7:8::",
        "12345::",
        "gggg::",
        ":1:2:3:4:5:6:7:8",
        "1:2:3:4:5:6:7:8:",
        "1::2%",
        "%eth0",
        "1.2.3.4",
        "1.2.3.4%eth0",
        "::ffff:01.2.3.4",
        "::ffff:1.2.3.256",
        "1:2:3:4:5:6:7:1.2.3.4",
        "1.2.3.4::",
        "fe80::1%eth 0",
        "fe80::1%eth_0",
        "fe80::1%a~b",
        "fe80::1%a%b",
        "-1::",
        "1:2::3:4::5",
        " ::1",
        "::1 ",
    };
    for (invalid) |text| {
        try testing.expect(core.parse_ipv6(text) == null);
    }
}

test "is_ip matches Node strictness table" {
    const Case = struct {
        text: []const u8,
        family: u32,
    };
    const cases: []const Case = &.{
        .{
            .text = "1.2.3.4",
            .family = 4,
        },
        .{
            .text = "01.2.3.4",
            .family = 0,
        },
        .{
            .text = "::",
            .family = 6,
        },
        .{
            .text = "::1",
            .family = 6,
        },
        .{
            .text = "fe80::1%eth0",
            .family = 6,
        },
        .{
            .text = "::%eth0",
            .family = 6,
        },
        .{
            .text = "::ffff:1.2.3.4",
            .family = 6,
        },
        .{
            .text = "example.com",
            .family = 0,
        },
        .{
            .text = "",
            .family = 0,
        },
    };
    for (cases) |case| {
        try testing.expectEqual(case.family, core.is_ip(case.text));
    }
}

test "format_ipv6 compresses runs and prints embedded forms" {
    const Case = struct {
        text: []const u8,
        expected: []const u8,
    };
    const cases: []const Case = &.{
        .{
            .text = "::",
            .expected = "::",
        },
        .{
            .text = "::1",
            .expected = "::1",
        },
        .{
            .text = "2001:db8:0:0:1:0:0:1",
            .expected = "2001:db8::1:0:0:1",
        },
        .{
            .text = "2001:0:0:1:0:0:0:1",
            .expected = "2001:0:0:1::1",
        },
        .{
            .text = "2001:db8:0:1:1:1:1:1",
            .expected = "2001:db8:0:1:1:1:1:1",
        },
        .{
            .text = "fe80:0:0:0:0:0:0:1",
            .expected = "fe80::1",
        },
        .{
            .text = "1:2:3:4:5:6:7:0",
            .expected = "1:2:3:4:5:6:7:0",
        },
        .{
            .text = "::ffff:192.0.2.1",
            .expected = "::ffff:192.0.2.1",
        },
        .{
            .text = "::192.0.2.1",
            .expected = "::192.0.2.1",
        },
        .{
            .text = "ff02:0:0:0:0:1:ff3c:4d5e",
            .expected = "ff02::1:ff3c:4d5e",
        },
    };
    for (cases) |case| {
        const address = core.parse_ipv6(case.text).?;
        var buffer: [64]u8 = [_]u8{0} ** 64;
        const formatted = core.format_ipv6(address, &buffer).?;
        try testing.expectEqualStrings(case.expected, formatted);
        const reparsed = core.parse_ipv6(formatted).?;
        try testing.expectEqualSlices(u8, &address, &reparsed);
    }
    var tiny: [2]u8 = [_]u8{0} ** 2;
    const loopback = core.parse_ipv6("::1").?;
    try testing.expect(core.format_ipv6(loopback, &tiny) == null);
    var exact: [3]u8 = [_]u8{0} ** 3;
    try testing.expectEqualStrings("::1", core.format_ipv6(loopback, &exact).?);
}

test "reverse_name builds in-addr and ip6 names" {
    var buffer: [128]u8 = [_]u8{0} ** 128;
    const ipv4_name = core.reverse_name("192.0.2.1", &buffer).?;
    try testing.expectEqualStrings("1.2.0.192.in-addr.arpa", ipv4_name);
    const ipv6_name = core.reverse_name("2001:db8::1", &buffer).?;
    const expected: []const u8 =
        "1.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0.0." ++
        "8.b.d.0.1.0.0.2.ip6.arpa";
    try testing.expectEqualStrings(expected, ipv6_name);
    try testing.expect(core.reverse_name("example.com", &buffer) == null);
    try testing.expect(core.reverse_name("fe80::1%eth0", &buffer) == null);
    try testing.expect(core.reverse_name("01.2.3.4", &buffer) == null);
    var tiny: [8]u8 = [_]u8{0} ** 8;
    try testing.expect(core.reverse_name("192.0.2.1", &tiny) == null);
}

test "parse_resolv_conf reads nameservers and skips the rest" {
    const text: []const u8 =
        "# a comment\n" ++
        "search example.com example.net\n" ++
        "nameserver 1.1.1.1\n" ++
        "nameserver 8.8.8.8 # google\n" ++
        "; another comment\n" ++
        "nameserver 2606:4700:4700::1111\n" ++
        "options ndots:5\n" ++
        "nameserver not-an-address\n" ++
        "nameserver\n" ++
        "nameserver fe80::1%eth0 ; scoped\n" ++
        "nameserver 1.1.1.1\n" ++
        "domain example.com";
    var servers: [8]core.AddressText = [_]core.AddressText{.{}} ** 8;
    const count: u32 = core.parse_resolv_conf(text, &servers);
    try testing.expectEqual(@as(u32, 5), count);
    try testing.expectEqualStrings("1.1.1.1", servers[0].text());
    try testing.expectEqual(@as(u32, 4), servers[0].family);
    try testing.expectEqualStrings("8.8.8.8", servers[1].text());
    try testing.expectEqualStrings("2606:4700:4700::1111", servers[2].text());
    try testing.expectEqual(@as(u32, 6), servers[2].family);
    try testing.expectEqualStrings("fe80::1%eth0", servers[3].text());
    try testing.expectEqualStrings("1.1.1.1", servers[4].text());
}

test "parse_resolv_conf handles tabs carriage returns and capacity" {
    const text: []const u8 = "nameserver\t9.9.9.9\r\nnameserver 1.0.0.1\r\n";
    var servers: [1]core.AddressText = [_]core.AddressText{.{}} ** 1;
    const count: u32 = core.parse_resolv_conf(text, &servers);
    try testing.expectEqual(@as(u32, 1), count);
    try testing.expectEqualStrings("9.9.9.9", servers[0].text());
    var roomy: [4]core.AddressText = [_]core.AddressText{.{}} ** 4;
    try testing.expectEqual(@as(u32, 0), core.parse_resolv_conf("", &roomy));
    try testing.expectEqual(@as(u32, 0), core.parse_resolv_conf("# only\n", &roomy));
}

test "parse_hosts matches names aliases case and comments" {
    const text: []const u8 =
        "127.0.0.1 localhost\n" ++
        "::1 localhost ip6-localhost\n" ++
        "192.168.1.10 MyHost.example.com myhost # the machine\n" ++
        "192.168.1.11 other.example.com\n" ++
        "10.0.0.5 myhost.example.com backup\n" ++
        "# 10.0.0.6 myhost.example.com\n" ++
        "not-an-ip myhost.example.com\n" ++
        "fe80::5 myhost.example.com\n";
    var out: [8]core.AddressText = [_]core.AddressText{.{}} ** 8;
    const count: u32 = core.parse_hosts(text, "MYHOST.EXAMPLE.COM", 0, &out);
    try testing.expectEqual(@as(u32, 3), count);
    try testing.expectEqualStrings("192.168.1.10", out[0].text());
    try testing.expectEqualStrings("10.0.0.5", out[1].text());
    try testing.expectEqualStrings("fe80::5", out[2].text());
    try testing.expectEqual(@as(u32, 6), out[2].family);
    const alias_count: u32 = core.parse_hosts(text, "myhost", 0, &out);
    try testing.expectEqual(@as(u32, 1), alias_count);
    const dotted_count: u32 = core.parse_hosts(text, "localhost.", 0, &out);
    try testing.expectEqual(@as(u32, 2), dotted_count);
    try testing.expectEqualStrings("127.0.0.1", out[0].text());
    try testing.expectEqualStrings("::1", out[1].text());
}

test "parse_hosts filters by family and respects capacity" {
    const text: []const u8 =
        "192.168.1.10 host.example.com\n" ++
        "::1 host.example.com\n" ++
        "10.0.0.5 host.example.com\n";
    var out: [8]core.AddressText = [_]core.AddressText{.{}} ** 8;
    const ipv4_count: u32 = core.parse_hosts(text, "host.example.com", 4, &out);
    try testing.expectEqual(@as(u32, 2), ipv4_count);
    try testing.expectEqualStrings("192.168.1.10", out[0].text());
    try testing.expectEqualStrings("10.0.0.5", out[1].text());
    const ipv6_count: u32 = core.parse_hosts(text, "host.example.com", 6, &out);
    try testing.expectEqual(@as(u32, 1), ipv6_count);
    try testing.expectEqualStrings("::1", out[0].text());
    try testing.expectEqual(@as(u32, 0), core.parse_hosts(text, "host.example.com", 5, &out));
    try testing.expectEqual(@as(u32, 0), core.parse_hosts(text, "missing.example.com", 0, &out));
    try testing.expectEqual(@as(u32, 0), core.parse_hosts(text, "", 0, &out));
    var small: [1]core.AddressText = [_]core.AddressText{.{}} ** 1;
    const small_count: u32 = core.parse_hosts(text, "host.example.com", 0, &small);
    try testing.expectEqual(@as(u32, 1), small_count);
}

test "query built by build_query is refused as a response" {
    var buffer: [512]u8 = [_]u8{0} ** 512;
    const length = core.build_query(&buffer, 42, "example.com", core.RecordType.A, true).?;
    var answers: [2]core.Answer = [_]core.Answer{.{}} ** 2;
    const result = core.parse_response(buffer[0..length], 42, &answers);
    switch (result) {
        .ok => {
            unreachable;
        },
        .malformed => {
            try testing.expect(length > 12);
        },
    }
}

test "decoders refuse record data outside the message" {
    const message: []const u8 = &.{ 1, 2, 3, 4 };
    var answer: core.Answer = .{
        .record_type = core.RecordType.A,
        .data_offset = 2,
        .data_length = 4,
    };
    try testing.expect(core.decode_a(message, &answer) == null);
    answer.data_offset = 0;
    const address = core.decode_a(message, &answer).?;
    try testing.expectEqualSlices(u8, &.{ 1, 2, 3, 4 }, &address);
    try testing.expectEqualSlices(u8, message, answer.rdata(message));
}
