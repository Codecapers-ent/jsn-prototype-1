//
// Declares the part of libyaml 0.2.5's C interface (include/yaml.h) that Bun.YAML.parse uses: the
// parser, its events and the functions that drive them. build.zig's link_yaml links the library.
//

const std = @import("std");

//
// yaml_encoding_t's YAML_UTF8_ENCODING.
//
pub const utf8_encoding: c_uint = 1;

//
// yaml_error_type_t's YAML_MEMORY_ERROR.
//
pub const memory_error: c_uint = 1;

//
// yaml_scalar_style_t's YAML_PLAIN_SCALAR_STYLE.
//
pub const plain_style: c_uint = 1;

//
// The size of struct yaml_parser_s on a 64-bit target, whose fields after the problem are the
// library's own.
//
pub const parser_size = 480;

//
// struct yaml_parser_s: the fields a caller reads after an error, and the rest as plain memory.
//
pub const Parser = extern struct {
    failure: c_uint,
    problem: ?[*:0]const u8,
    rest: [parser_size - 16]u8 align(8),
};

//
// yaml_event_type_t.
//
pub const EventKind = enum(c_uint) {
    none,
    stream_start,
    stream_end,
    document_start,
    document_end,
    alias,
    scalar,
    sequence_start,
    sequence_end,
    mapping_start,
    mapping_end,
};

//
// yaml_mark_t.
//
pub const Mark = extern struct {
    index: usize = 0,
    line: usize = 0,
    column: usize = 0,
};

//
// The data of an alias event.
//
pub const AliasData = extern struct {
    anchor: [*:0]const u8,
};

//
// The data of a scalar event.
//
pub const ScalarData = extern struct {
    anchor: ?[*:0]const u8,
    tag: ?[*:0]const u8,
    value: [*]const u8,
    length: usize,
    plain_implicit: c_int,
    quoted_implicit: c_int,
    style: c_uint,
};

//
// The data of the event that starts a sequence or a mapping, which have the same layout.
//
pub const CollectionStartData = extern struct {
    anchor: ?[*:0]const u8,
    tag: ?[*:0]const u8,
    implicit: c_int,
    style: c_uint,
};

//
// The data of an event, by its kind.
//
pub const EventData = extern union {
    alias: AliasData,
    scalar: ScalarData,
    collection_start: CollectionStartData,
    words: [6]u64,
};

//
// yaml_event_t.
//
pub const Event = extern struct {
    kind: EventKind = .none,
    data: EventData = .{ .words = @splat(0) },
    start_mark: Mark = .{},
    end_mark: Mark = .{},
};

pub extern fn yaml_parser_initialize(parser: *Parser) c_int;
pub extern fn yaml_parser_delete(parser: *Parser) void;
pub extern fn yaml_parser_set_encoding(parser: *Parser, encoding: c_uint) void;
pub extern fn yaml_parser_set_input_string(parser: *Parser, input: [*]const u8, size: usize) void;
pub extern fn yaml_parser_parse(parser: *Parser, event: *Event) c_int;
pub extern fn yaml_event_delete(event: *Event) void;

test "the structures have libyaml's sizes" {
    try std.testing.expectEqual(480, @sizeOf(Parser));
    try std.testing.expectEqual(104, @sizeOf(Event));
}
