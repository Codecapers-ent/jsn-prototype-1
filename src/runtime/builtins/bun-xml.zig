//
// Implements Bun.XML: parse, which makes JavaScript values of the document that expat, an
// unmodified C library (build.zig's link_expat), reads, in the two shapes the sinks of Bun
// 1.4.5's src/parsers/xml.rs build, and stringify, a port of its
// src/runtime/api/XMLObject.rs.
//

const std = @import("std");
const conversions = @import("../conversions.zig");
const date_module = @import("date.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const node_modules = @import("node-modules.zig");
const node_shared = @import("node-shared.zig");
const node_url = @import("node-url.zig");
const object = @import("../object.zig");
const runtime_state = @import("../runtime-state.zig");
const stack_limit = @import("../stack-limit.zig");
const string = @import("../string.zig");
const text_format = @import("bun-text-format.zig");
const value_module = @import("../value.zig");

const ArrayList = std.ArrayList;
const MessageText = errors.MessageText;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const null_value = value_module.null_value;
const undefined_value = value_module.undefined_value;

//
// An expat parser.
//
pub const Parser = opaque {};

//
// expat's handlers, each called with the collector as its first argument.
//
pub const StartHandler = fn (
    data: ?*anyopaque,
    name: [*:0]const u8,
    attributes: [*:null]const ?[*:0]const u8,
) callconv(.c) void;
pub const EndHandler = fn (data: ?*anyopaque, name: [*:0]const u8) callconv(.c) void;
pub const TextHandler = fn (data: ?*anyopaque, text: [*]const u8, length: c_int) callconv(.c) void;
pub const CommentHandler = fn (data: ?*anyopaque, text: [*:0]const u8) callconv(.c) void;
pub const InstructionHandler = fn (
    data: ?*anyopaque,
    target: [*:0]const u8,
    data_text: [*:0]const u8,
) callconv(.c) void;

//
// The functions of expat's interface (expat.h) parse calls.
//
pub extern fn XML_ParserCreate(encoding: ?[*:0]const u8) ?*Parser;
pub extern fn XML_ParserFree(parser: *Parser) void;
pub extern fn XML_SetUserData(parser: *Parser, data: ?*anyopaque) void;
pub extern fn XML_SetElementHandler(
    parser: *Parser,
    start: *const StartHandler,
    end: *const EndHandler,
) void;
pub extern fn XML_SetCharacterDataHandler(parser: *Parser, handler: *const TextHandler) void;
pub extern fn XML_SetCommentHandler(parser: *Parser, handler: *const CommentHandler) void;
pub extern fn XML_SetProcessingInstructionHandler(
    parser: *Parser,
    handler: *const InstructionHandler,
) void;
pub extern fn XML_SetDefaultHandlerExpand(parser: *Parser, handler: *const TextHandler) void;
pub extern fn XML_SetParamEntityParsing(parser: *Parser, parsing: c_int) c_int;
pub extern fn XML_StopParser(parser: *Parser, resumable: u8) c_int;
pub extern fn XML_Parse(parser: *Parser, text: [*]const u8, length: c_int, is_final: c_int) c_int;
pub extern fn XML_GetErrorCode(parser: *Parser) c_int;
pub extern fn XML_ErrorString(code: c_int) ?[*:0]const u8;

//
// The start of every message of parse's SyntaxErrors.
//
pub const parse_prefix = "XML Parse error: ";

//
// XML_PARAM_ENTITY_PARSING_ALWAYS: parameter entities declared in the document are read. External
// ones are not, as no handler for them is set.
//
pub const parameter_entities_always: c_int = 2;

//
// MAX_DEPTH: how many elements may be open at once.
//
pub const depth_max: u32 = 100_000;

//
// How many bytes of a document expat is given at a time, whose count is a C int.
//
pub const piece_length: usize = 1 << 30;

//
// The message for an object written inside itself.
//
pub const circular_message = "Converting circular structure to XML";

//
// The message for a child that is no element, comment or processing instruction.
//
pub const child_message = "XML.stringify: element children must be strings, " ++
    "{ name, attributes, children } elements, { comment } or { target, data }";

//
// What an event of a document is.
//
pub const EventKind = enum(u8) {
    //
    // The start of an element, its name in `first`.
    //
    start,

    //
    // An attribute of the element just started, its name in `first` and its value in `second`.
    //
    attribute,

    //
    // Character data, in `first`.
    //
    text,

    //
    // A comment, in `first`.
    //
    comment,

    //
    // A processing instruction, its target in `first` and its data in `second`.
    //
    instruction,

    //
    // The end of an element.
    //
    end,
};

//
// A piece of the collected text.
//
pub const Piece = struct {
    //
    // Where it starts.
    //
    start: usize,

    //
    // Where it ends.
    //
    end: usize,
};

//
// One event of a document.
//
pub const Event = struct {
    //
    // What happened.
    //
    kind: EventKind,

    //
    // The first text of the event.
    //
    first: Piece,

    //
    // The second text of the event.
    //
    second: Piece,
};

//
// What expat's handlers collect of a document, which the JavaScript values are made of
// afterwards, so that no value is made while expat runs.
//
pub const Collector = struct {
    //
    // The runtime, whose memory the lists below take.
    //
    rt: *Runtime,

    //
    // The parser, which a handler stops when the elements are too deep.
    //
    parser: *Parser,

    //
    // The events in the document's order.
    //
    events: ArrayList(Event),

    //
    // The text the events' pieces are parts of, UTF-8.
    //
    text: ArrayList(u8),

    //
    // How many elements are open.
    //
    depth: u32,

    //
    // Whether more than depth_max elements were open.
    //
    too_deep: bool,
};

//
// Returns the collector a handler was called with.
//
pub fn collector_of(data: ?*anyopaque) *Collector {
    return @ptrCast(@alignCast(data.?));
}

//
// Appends bytes to the collected text and returns the piece they are.
//
pub fn collect_text(collector: *Collector, bytes: []const u8) Piece {
    const rt = collector.rt;
    const start = collector.text.items.len;
    collector.text.appendSlice(node_url.allocator_of(rt), bytes) catch node_url.out_of_memory(rt);
    return .{
        .start = start,
        .end = collector.text.items.len,
    };
}

//
// Appends an event.
//
pub fn collect_event(collector: *Collector, kind: EventKind, first: Piece, second: Piece) void {
    const rt = collector.rt;
    const event: Event = .{
        .kind = kind,
        .first = first,
        .second = second,
    };
    collector.events.append(node_url.allocator_of(rt), event) catch node_url.out_of_memory(rt);
}

//
// The handler of a start tag, whose attributes come as names and values by turns.
//
pub fn on_start(
    data: ?*anyopaque,
    name: [*:0]const u8,
    attributes: [*:null]const ?[*:0]const u8,
) callconv(.c) void {
    const collector = collector_of(data);
    collector.depth += 1;
    if (collector.depth > depth_max) {
        collector.too_deep = true;
        _ = XML_StopParser(collector.parser, 0);
        return;
    }
    const element = collect_text(collector, std.mem.span(name));
    collect_event(collector, .start, element, element);
    var index: usize = 0;
    while (attributes[index]) |attribute_name| : (index += 2) {
        const first = collect_text(collector, std.mem.span(attribute_name));
        const second = collect_text(collector, std.mem.span(attributes[index + 1].?));
        collect_event(collector, .attribute, first, second);
    }
}

//
// The handler of an end tag.
//
pub fn on_end(data: ?*anyopaque, name: [*:0]const u8) callconv(.c) void {
    _ = name;
    const collector = collector_of(data);
    collector.depth -= 1;
    const nothing = collect_text(collector, "");
    collect_event(collector, .end, nothing, nothing);
}

//
// The handler of character data, which expat gives in parts: a part right after another one
// belongs to the same text.
//
pub fn on_text(data: ?*anyopaque, text: [*]const u8, length: c_int) callconv(.c) void {
    const collector = collector_of(data);
    const piece = collect_text(collector, text[0..@intCast(length)]);
    const events = collector.events.items;
    if (events.len > 0 and events[events.len - 1].kind == .text) {
        events[events.len - 1].first.end = piece.end;
        return;
    }
    collect_event(collector, .text, piece, piece);
}

//
// The handler of a comment, for the node tree. One outside the root element is left out.
//
pub fn on_comment(data: ?*anyopaque, text: [*:0]const u8) callconv(.c) void {
    const collector = collector_of(data);
    if (collector.depth == 0) {
        return;
    }
    const piece = collect_text(collector, std.mem.span(text));
    collect_event(collector, .comment, piece, piece);
}

//
// The handler of a processing instruction, for the node tree. One outside the root element is
// left out.
//
pub fn on_instruction(
    data: ?*anyopaque,
    target: [*:0]const u8,
    data_text: [*:0]const u8,
) callconv(.c) void {
    const collector = collector_of(data);
    if (collector.depth == 0) {
        return;
    }
    const first = collect_text(collector, std.mem.span(target));
    const second = collect_text(collector, std.mem.span(data_text));
    collect_event(collector, .instruction, first, second);
}

//
// The handler of markup no other handler takes. In an element, one that starts with & is a
// reference to an entity that was not read, which Bun keeps as the document has it.
//
pub fn on_default(data: ?*anyopaque, text: [*]const u8, length: c_int) callconv(.c) void {
    const collector = collector_of(data);
    if (collector.depth > 0 and length > 1 and text[0] == '&') {
        on_text(data, text, length);
    }
}

//
// Defines Bun.XML, an object with parse and stringify, on `bun`.
//
pub fn define_xml(rt: *Runtime, bun: Value, state: Value) Thrown!void {
    const xml = object.create_plain_object(rt);
    _ = node_shared.define_method_on(rt, xml, "parse", parse, 2, state, true);
    _ = node_shared.define_method_on(rt, xml, "stringify", stringify, 3, state, true);
    node_modules.define_enumerable(rt, bun, "XML", xml);
}

//
// Bun.XML.parse(input, options): an XML document as a compact object, or as a tree of nodes with
// { compact: false }.
//
pub fn parse(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const allocator = node_url.allocator_of(rt);
    const input = try text_format.read_input(rt, argument(call, 0));
    defer allocator.free(input.bytes);
    const compact = try read_compact(rt, argument(call, 1));

    // A string is decoded already, so its declaration's encoding is not acted upon.
    var encoding: ?[*:0]const u8 = null;
    if (input.is_text) {
        encoding = "UTF-8";
    }
    const parser = XML_ParserCreate(encoding) orelse node_url.out_of_memory(rt);
    defer XML_ParserFree(parser);
    var collector: Collector = .{
        .rt = rt,
        .parser = parser,
        .events = .empty,
        .text = .empty,
        .depth = 0,
        .too_deep = false,
    };
    defer collector.events.deinit(allocator);
    defer collector.text.deinit(allocator);
    XML_SetUserData(parser, &collector);
    _ = XML_SetParamEntityParsing(parser, parameter_entities_always);
    XML_SetElementHandler(parser, &on_start, &on_end);
    XML_SetCharacterDataHandler(parser, &on_text);
    XML_SetDefaultHandlerExpand(parser, &on_default);
    if (!compact) {
        XML_SetCommentHandler(parser, &on_comment);
        XML_SetProcessingInstructionHandler(parser, &on_instruction);
    }
    if (!parse_pieces(parser, input.bytes)) {
        if (collector.too_deep) {
            return stack_limit.throw_stack_overflow(rt);
        }
        const message = XML_ErrorString(XML_GetErrorCode(parser)) orelse "Unable to parse XML";
        return text_format.throw_parse_error(rt, parse_prefix, std.mem.span(message));
    }
    if (compact) {
        return compact_value(rt, &collector);
    }
    return node_value(rt, &collector);
}

//
// Reads parse's options: whether to make the compact object, which is the default.
//
pub fn read_compact(rt: *Runtime, options: Value) Thrown!bool {
    if (value_module.is_nullish(options)) {
        return true;
    }
    if (!node_shared.has_object_type(options)) {
        return node_url.throw_coded(
            rt,
            "ERR_INVALID_ARG_TYPE",
            "XML.parse options must be an object",
            null,
        );
    }
    const compact = try node_shared.property(rt, options, "compact");
    if (compact == undefined_value) {
        return true;
    }
    if (!value_module.is_boolean(compact)) {
        var message: MessageText = .empty;
        defer message.deinit(node_url.allocator_of(rt));
        errors.append_text(
            rt,
            &message,
            "The \"compact\" property must be of type boolean, got ",
        );
        errors.append_typeof(rt, &message, compact);
        return node_url.throw_coded(rt, "ERR_INVALID_ARG_TYPE", message.items, null);
    }
    return compact == value_module.true_value;
}

//
// Gives expat the document piece by piece and returns whether it is well formed.
//
pub fn parse_pieces(parser: *Parser, bytes: []const u8) bool {
    var rest = bytes;
    while (rest.len > piece_length) {
        if (XML_Parse(parser, rest.ptr, piece_length, 0) != 1) {
            return false;
        }
        rest = rest[piece_length..];
    }
    return XML_Parse(parser, rest.ptr, @intCast(rest.len), 1) == 1;
}

//
// Returns a piece of the collected text as a JavaScript string.
//
pub fn piece_value(rt: *Runtime, collector: *const Collector, piece: Piece) Value {
    return node_url.value_of_utf8(rt, collector.text.items[piece.start..piece.end]);
}

//
// CompactFrame: an open element of the compact object. Its object is in the array of open
// objects, where the collector of memory finds it.
//
pub const CompactFrame = struct {
    //
    // The event that started the element.
    //
    start: usize,

    //
    // Whether the element has an attribute.
    //
    has_attributes: bool,

    //
    // Whether the element has a child element.
    //
    has_elements: bool,

    //
    // Whether #text has its place among the element's properties.
    //
    has_text: bool,

    //
    // How many runs of text there were before the element's own.
    //
    text_mark: usize,
};

//
// CompactSink: makes { "@name": attribute, child: value, "#text": text } for the root element,
// under its name. A name that repeats holds an array of its values.
//
pub fn compact_value(rt: *Runtime, collector: *const Collector) Thrown!Value {
    const allocator = node_url.allocator_of(rt);
    var frames: ArrayList(CompactFrame) = .empty;
    defer frames.deinit(allocator);
    var runs: ArrayList(Piece) = .empty;
    defer runs.deinit(allocator);
    const text_key = object.key_from_bytes(rt, "#text");

    // The document's object, then the object of each open element.
    const open = node_shared.make_array(rt);
    const document = object.create_plain_object(rt);
    _ = try node_shared.array_push(rt, open, document);
    for (collector.events.items, 0..) |event, position| {
        const current = try node_shared.array_at(rt, open, frames.items.len);
        switch (event.kind) {
            .start => {
                frames.append(allocator, .{
                    .start = position,
                    .has_attributes = false,
                    .has_elements = false,
                    .has_text = false,
                    .text_mark = runs.items.len,
                }) catch node_url.out_of_memory(rt);
                const made = object.create_plain_object(rt);
                try node_shared.array_set(rt, open, frames.items.len, made);
            },
            .attribute => {
                const frame = &frames.items[frames.items.len - 1];
                frame.has_attributes = true;
                const at = node_shared.text_value(rt, "@");
                const name = try string.concat(rt, at, piece_value(rt, collector, event.first));
                const key = object.key_from_string(rt, name);
                const value = piece_value(rt, collector, event.second);
                try object.create_data_property_or_throw(rt, current, key, value);
            },
            .text => {
                runs.append(allocator, event.first) catch node_url.out_of_memory(rt);
                const frame = &frames.items[frames.items.len - 1];
                if (!frame.has_text and !is_white_space(collector, event.first)) {
                    frame.has_text = true;
                    try object.create_data_property_or_throw(rt, current, text_key, null_value);
                }
            },
            .end => {
                const frame = frames.pop().?;
                const text = concat_text(rt, collector, runs.items[frame.text_mark..], frame);
                runs.shrinkRetainingCapacity(frame.text_mark);
                var value = current;
                if (!frame.has_elements and !frame.has_attributes) {
                    value = text;
                } else if (frame.has_text or
                    (!frame.has_elements and string.length_of(text) > 0))
                {
                    try object.create_data_property_or_throw(rt, current, text_key, text);
                }
                const parent = try node_shared.array_at(rt, open, frames.items.len);
                const name = piece_value(rt, collector, collector.events.items[frame.start].first);
                try add_child(rt, parent, object.key_from_string(rt, name), value);
                if (frames.items.len > 0) {
                    frames.items[frames.items.len - 1].has_elements = true;
                }
            },
            .comment, .instruction => {},
        }
    }
    return document;
}

//
// concat_text: an element's runs of text as one string, without those of white space alone when
// it has child elements, between which they are layout.
//
pub fn concat_text(
    rt: *Runtime,
    collector: *const Collector,
    runs: []const Piece,
    frame: CompactFrame,
) Value {
    const allocator = node_url.allocator_of(rt);
    var text: ArrayList(u8) = .empty;
    defer text.deinit(allocator);
    for (runs) |run| {
        if (frame.has_elements and is_white_space(collector, run)) {
            continue;
        }
        text.appendSlice(
            allocator,
            collector.text.items[run.start..run.end],
        ) catch node_url.out_of_memory(rt);
    }
    return node_url.value_of_utf8(rt, text.items);
}

//
// is_ws_only: whether a run of text is only the white space XML names.
//
pub fn is_white_space(collector: *const Collector, run: Piece) bool {
    const text = collector.text.items[run.start..run.end];
    return std.mem.findNone(u8, text, " \t\r\n") == null;
}

//
// Gives an element's object a child: the first of a name is the property's value, and a later
// one makes the value an array and joins it. A child's own value is never an array.
//
pub fn add_child(rt: *Runtime, parent: Value, key: Value, value: Value) Thrown!void {
    var found: object.PropertyDescriptor = undefined;
    if (!try object.get_own_property(rt, parent, key, &found)) {
        return object.create_data_property_or_throw(rt, parent, key, value);
    }
    if (object.is_array(found.value)) {
        _ = try node_shared.array_push(rt, found.value, value);
        return;
    }
    const list = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, list, found.value);
    _ = try node_shared.array_push(rt, list, value);
    try object.create_data_property_or_throw(rt, parent, key, list);
}

//
// NodeSink: makes { name, attributes, children } for each element, whose children are texts,
// elements, { comment } and { target, data }.
//
pub fn node_value(rt: *Runtime, collector: *const Collector) Thrown!Value {
    // The children of the document, then those of each open element, and beside them the
    // attributes of each open element.
    const open = node_shared.make_array(rt);
    const attributes = node_shared.make_array(rt);
    const roots = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, open, roots);
    var depth: u64 = 0;
    for (collector.events.items) |event| {
        const children = try node_shared.array_at(rt, open, depth);
        const first = piece_value(rt, collector, event.first);
        switch (event.kind) {
            .start => {
                const node = object.create_plain_object(rt);
                const values = object.create_plain_object(rt);
                const list = node_shared.make_array(rt);
                node_modules.define_enumerable(rt, node, "name", first);
                node_modules.define_enumerable(rt, node, "attributes", values);
                node_modules.define_enumerable(rt, node, "children", list);
                _ = try node_shared.array_push(rt, children, node);
                try node_shared.array_set(rt, attributes, depth, values);
                depth += 1;
                try node_shared.array_set(rt, open, depth, list);
            },
            .attribute => {
                const values = try node_shared.array_at(rt, attributes, depth - 1);
                const key = object.key_from_string(rt, first);
                const value = piece_value(rt, collector, event.second);
                try object.create_data_property_or_throw(rt, values, key, value);
            },
            .text => {
                if (string.length_of(first) > 0) {
                    _ = try node_shared.array_push(rt, children, first);
                }
            },
            .comment => {
                const node = object.create_plain_object(rt);
                node_modules.define_enumerable(rt, node, "comment", first);
                _ = try node_shared.array_push(rt, children, node);
            },
            .instruction => {
                const node = object.create_plain_object(rt);
                const second = piece_value(rt, collector, event.second);
                node_modules.define_enumerable(rt, node, "target", first);
                node_modules.define_enumerable(rt, node, "data", second);
                _ = try node_shared.array_push(rt, children, node);
            },
            .end => {
                depth -= 1;
            },
        }
    }
    return node_shared.array_at(rt, roots, 0);
}

//
// Bun.XML.stringify(value, replacer, space): an XML document of a compact object or a node, or
// undefined for a value JSON.stringify leaves out.
//
pub fn stringify(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const value = argument(call, 0);
    if (text_format.is_skipped(value)) {
        return undefined_value;
    }
    if (!value_module.is_nullish(argument(call, 1))) {
        return text_format.throw_plain(
            rt,
            "XML.stringify does not support the replacer argument",
        );
    }
    const root = try text_format.unwrap_boxed_primitive(rt, value);
    if (!value_module.is_object(root) or object.is_array(root)) {
        return text_format.throw_plain(rt, "XML.stringify expects an object: a " ++
            "{ name, attributes, children } node or an object with a single root element key");
    }
    const allocator = node_url.allocator_of(rt);
    var stringifier: Stringifier = .{
        .builder = .empty,
        .visiting = .empty,
        .indent = 0,
        .space = try read_space(rt, argument(call, 2)),
    };
    defer stringifier.builder.deinit(allocator);
    defer stringifier.visiting.deinit(allocator);
    if (try is_node(rt, root)) {
        const name = try node_shared.property(rt, root, "name");
        try stringify_node(rt, &stringifier, root, name);
    } else {
        try mark_visiting(rt, &stringifier, root);
        try stringify_compact_document(rt, &stringifier, root);
        _ = stringifier.visiting.pop();
    }
    return string.string_from_wtf8(rt, stringifier.builder.items);
}

//
// is_node: whether a top-level value is a node: it has a string name, and children or
// attributes, which count when they are its own and undefined too.
//
pub fn is_node(rt: *Runtime, value: Value) Thrown!bool {
    const name = try node_shared.property(rt, value, "name");
    if (!value_module.is_string(name)) {
        return false;
    }
    for ([_][]const u8{ "children", "attributes" }) |field| {
        if (try node_shared.property(rt, value, field) != undefined_value) {
            return true;
        }
        var found: object.PropertyDescriptor = undefined;
        const key = object.key_from_bytes(rt, field);
        if (try object.get_own_property(rt, value, key, &found)) {
            return true;
        }
    }
    return false;
}

//
// Space: what a level of depth is indented with, as JSON.stringify's `space` says.
//
pub const Space = union(enum) {
    //
    // No indentation and no line breaks.
    //
    minified,

    //
    // This many spaces.
    //
    number: u32,

    //
    // A string of at most ten units.
    //
    text: Value,
};

//
// Space::init: reads stringify's `space`.
//
pub fn read_space(rt: *Runtime, given: Value) Thrown!Space {
    const space = try text_format.unwrap_boxed_primitive(rt, given);
    if (value_module.is_number(space)) {
        const number = value_module.to_number_unchecked(space);
        if (std.math.isNan(number) or number < 1) {
            return .minified;
        }
        return .{ .number = @intFromFloat(@min(number, 10)) };
    }
    if (value_module.is_string(space) and string.length_of(space) > 0) {
        return .{ .text = string.substring(rt, space, 0, @min(string.length_of(space), 10)) };
    }
    return .minified;
}

//
// Stringifier: the document being written.
//
pub const Stringifier = struct {
    //
    // The document so far, in WTF-8.
    //
    builder: MessageText,

    //
    // The objects being written.
    //
    visiting: text_format.Visiting,

    //
    // How many levels deep the next line is.
    //
    indent: u64,

    //
    // What a level is indented with.
    //
    space: Space,
};

//
// Scalar: how a value is written as content or as an attribute's value.
//
pub const Scalar = union(enum) {
    //
    // Left out.
    //
    skip,

    //
    // An empty element, or no text.
    //
    empty,

    //
    // A string.
    //
    text: Value,
};

//
// mark_visiting: adds an object to those being written, or throws for a cycle.
//
pub fn mark_visiting(rt: *Runtime, stringifier: *Stringifier, value: Value) Thrown!void {
    return text_format.mark_visiting(rt, &stringifier.visiting, value, circular_message);
}

//
// Returns whether a child out of its wrapper is a node rather than a text.
//
pub fn is_node_child(child: Value) bool {
    return value_module.is_object(child) and !object.is_array(child) and
        !date_module.is_date(child);
}

//
// stringify_node: writes { name, attributes, children } as an element. `name` is the node's name
// property, read already.
//
pub fn stringify_node(
    rt: *Runtime,
    stringifier: *Stringifier,
    node: Value,
    name: Value,
) Thrown!void {
    try stack_limit.check_stack(rt);
    try mark_visiting(rt, stringifier, node);
    if (!value_module.is_string(name)) {
        return text_format.throw_plain(rt, child_message);
    }
    try check_name(rt, name, "element");
    errors.append_text(rt, &stringifier.builder, "<");
    errors.append_string(rt, &stringifier.builder, name);
    try stringify_node_attributes(rt, stringifier, node);
    try stringify_node_children(rt, stringifier, node, name);
    _ = stringifier.visiting.pop();
}

//
// Writes the attributes of a node.
//
pub fn stringify_node_attributes(
    rt: *Runtime,
    stringifier: *Stringifier,
    node: Value,
) Thrown!void {
    const attributes = try node_shared.property(rt, node, "attributes");
    if (value_module.is_nullish(attributes)) {
        return;
    }
    if (!value_module.is_object(attributes) or object.is_array(attributes)) {
        return text_format.throw_plain(
            rt,
            "XML.stringify: a node's attributes must be an object",
        );
    }
    const keys = try object.own_property_keys(rt, attributes);
    var position: u64 = 0;
    while (try text_format.next_key(rt, attributes, keys, &position)) |key| {
        const value = try object.get_property(rt, attributes, key);
        switch (try scalar(rt, value, "an attribute value")) {
            .skip, .empty => {},
            .text => |text| {
                try append_attribute(rt, stringifier, object.key_to_value(rt, key), text);
            },
        }
    }
}

//
// Writes the children of a node and its end tag. Children that are all markup are indented, and
// any text child keeps the content on one line, so the text stays as it is.
//
pub fn stringify_node_children(
    rt: *Runtime,
    stringifier: *Stringifier,
    node: Value,
    name: Value,
) Thrown!void {
    const builder = &stringifier.builder;
    const children = try node_shared.property(rt, node, "children");
    if (value_module.is_nullish(children)) {
        errors.append_text(rt, builder, "/>");
        return;
    }
    if (!object.is_array(children)) {
        return text_format.throw_plain(
            rt,
            "XML.stringify: a node's children must be an array",
        );
    }
    var count: u64 = 0;
    var has_text = false;
    var index: u64 = 0;
    while (index < try node_shared.array_length(rt, children)) : (index += 1) {
        const given = try node_shared.array_at(rt, children, index);
        const child = try text_format.unwrap_boxed_primitive(rt, given);
        if (child == null_value or text_format.is_skipped(child)) {
            continue;
        }
        count += 1;
        if (!is_node_child(child)) {
            has_text = true;
        }
    }
    if (count == 0) {
        errors.append_text(rt, builder, "/>");
        return;
    }
    errors.append_text(rt, builder, ">");
    const pretty = stringifier.space != .minified and !has_text;
    if (pretty) {
        stringifier.indent += 1;
    }
    index = 0;
    while (index < try node_shared.array_length(rt, children)) : (index += 1) {
        const given = try node_shared.array_at(rt, children, index);
        const child = try text_format.unwrap_boxed_primitive(rt, given);
        if (child == null_value or text_format.is_skipped(child)) {
            continue;
        }
        if (pretty) {
            newline(rt, stringifier);
        }
        try stringify_node_child(rt, stringifier, child);
    }
    if (pretty) {
        stringifier.indent -= 1;
        newline(rt, stringifier);
    }
    append_end_tag(rt, stringifier, name);
}

//
// Writes one child of a node: an element, a comment, a processing instruction or a text.
//
pub fn stringify_node_child(
    rt: *Runtime,
    stringifier: *Stringifier,
    child: Value,
) Thrown!void {
    if (is_node_child(child)) {
        const name = try node_shared.property(rt, child, "name");
        if (name == undefined_value and try stringify_markup(rt, stringifier, child)) {
            return;
        }
        return stringify_node(rt, stringifier, child, name);
    }
    if (object.is_array(child)) {
        return text_format.throw_plain(
            rt,
            "XML.stringify: a node's children cannot contain arrays",
        );
    }
    switch (try scalar(rt, child, "a text child")) {
        .skip, .empty => {},
        .text => |text| try append_escaped(rt, stringifier, text, false),
    }
}

//
// stringify_markup: writes { comment } or { target, data }, and returns whether `child` is one.
//
pub fn stringify_markup(
    rt: *Runtime,
    stringifier: *Stringifier,
    child: Value,
) Thrown!bool {
    const comment = try node_shared.property(rt, child, "comment");
    if (comment != undefined_value) {
        if (try node_shared.property(rt, child, "target") != undefined_value) {
            return text_format.throw_plain(rt, "XML.stringify: a child with both 'comment' and " ++
                "'target' is neither a comment nor a processing instruction");
        }
        if (!value_module.is_string(comment)) {
            return text_format.throw_plain(
                rt,
                "XML.stringify: a comment node's 'comment' must be a string",
            );
        }
        try check_comment(rt, comment);
        errors.append_text(rt, &stringifier.builder, "<!--");
        errors.append_string(rt, &stringifier.builder, comment);
        errors.append_text(rt, &stringifier.builder, "-->");
        return true;
    }
    const target = try node_shared.property(rt, child, "target");
    if (target == undefined_value) {
        return false;
    }
    if (!value_module.is_string(target)) {
        return text_format.throw_plain(
            rt,
            "XML.stringify: a processing instruction's 'target' must be a string",
        );
    }
    try check_name(rt, target, "processing instruction target");
    if (is_xml_name(rt, target)) {
        return text_format.throw_plain(
            rt,
            "XML.stringify: 'xml' is reserved and cannot be a processing instruction target",
        );
    }
    errors.append_text(rt, &stringifier.builder, "<?");
    errors.append_string(rt, &stringifier.builder, target);
    const data = try node_shared.property(rt, child, "data");
    if (!value_module.is_nullish(data)) {
        if (!value_module.is_string(data)) {
            return text_format.throw_plain(
                rt,
                "XML.stringify: a processing instruction's 'data' must be a string",
            );
        }
        if (string.length_of(data) > 0) {
            try check_instruction_data(rt, data);
            errors.append_text(rt, &stringifier.builder, " ");
            errors.append_string(rt, &stringifier.builder, data);
        }
    }
    errors.append_text(rt, &stringifier.builder, "?>");
    return true;
}

//
// Returns whether a name is "xml" in any case, which XML reserves.
//
pub fn is_xml_name(rt: *Runtime, name: Value) bool {
    const units = string.units_of(rt, name);
    if (string.units_length(units) != 3) {
        return false;
    }
    for ("xml", 0..) |letter, index| {
        if (string.unit_at(units, index) | 0x20 != letter) {
            return false;
        }
    }
    return true;
}

//
// Throws an Error when a comment's text has a character XML has none for, holds -- or ends
// with -.
//
pub fn check_comment(rt: *Runtime, text: Value) Thrown!void {
    const units = string.units_of(rt, text);
    const length = string.units_length(units);
    var index: usize = 0;
    var after_dash = false;
    while (index < length) {
        const read = text_format.code_point_at(units, index);
        index += read.width;
        if (!is_xml_char(read.value)) {
            return throw_character(rt, read.value);
        }
        if (read.value == '-' and (after_dash or index == length)) {
            return text_format.throw_plain(
                rt,
                "XML.stringify: a comment cannot contain '--' or end with '-'",
            );
        }
        after_dash = read.value == '-';
    }
}

//
// Throws an Error when a processing instruction's data has a character XML has none for or
// holds ?>.
//
pub fn check_instruction_data(rt: *Runtime, text: Value) Thrown!void {
    const units = string.units_of(rt, text);
    const length = string.units_length(units);
    var index: usize = 0;
    var after_question = false;
    while (index < length) {
        const read = text_format.code_point_at(units, index);
        index += read.width;
        if (!is_xml_char(read.value)) {
            return throw_character(rt, read.value);
        }
        if (after_question and read.value == '>') {
            return text_format.throw_plain(
                rt,
                "XML.stringify: processing instruction data cannot contain '?>'",
            );
        }
        after_question = read.value == '?';
    }
}

//
// stringify_compact_document: writes { root: value } as the root element.
//
pub fn stringify_compact_document(
    rt: *Runtime,
    stringifier: *Stringifier,
    document: Value,
) Thrown!void {
    var root_name: Value = undefined_value;
    var root_value: Value = undefined_value;
    const keys = try object.own_property_keys(rt, document);
    var position: u64 = 0;
    while (try text_format.next_key(rt, document, keys, &position)) |key| {
        const given = try object.get_property(rt, document, key);
        const value = try text_format.unwrap_boxed_primitive(rt, given);
        if (text_format.is_skipped(value)) {
            continue;
        }
        const name = object.key_to_value(rt, key);
        if (starts_with(rt, name, '@') or starts_with(rt, name, '#')) {
            return text_format.throw_named(
                rt,
                "XML.stringify: the top-level object is the document, so it can only contain " ++
                    "the root element (found '",
                name,
                "')",
            );
        }
        if (root_name != undefined_value) {
            return text_format.throw_plain(rt, "XML.stringify: an XML document has exactly one " ++
                "root element, but the top-level object has more than one key");
        }
        if (object.is_array(value)) {
            return text_format.throw_named(
                rt,
                "XML.stringify: the root element '",
                name,
                "' cannot be an array (an XML document has exactly one root element)",
            );
        }
        root_name = name;
        root_value = value;
    }
    if (root_name == undefined_value) {
        return text_format.throw_plain(
            rt,
            "XML.stringify: the top-level object must have one key naming the root element",
        );
    }
    return stringify_compact_element(rt, stringifier, root_name, root_value, false);
}

//
// Returns whether a string starts with an ASCII character.
//
pub fn starts_with(rt: *Runtime, text: Value, character: u8) bool {
    return string.length_of(text) > 0 and
        string.unit_at(string.units_of(rt, text), 0) == character;
}

//
// has_output: whether a compact property writes anything: all but values left out and arrays of
// only those.
//
pub fn has_output(rt: *Runtime, given: Value) Thrown!bool {
    const value = try text_format.unwrap_boxed_primitive(rt, given);
    if (text_format.is_skipped(value)) {
        return false;
    }
    if (!object.is_array(value)) {
        return true;
    }
    var index: u64 = 0;
    while (index < try node_shared.array_length(rt, value)) : (index += 1) {
        const element = try node_shared.array_at(rt, value, index);
        if (!text_format.is_skipped(try text_format.unwrap_boxed_primitive(rt, element))) {
            return true;
        }
    }
    return false;
}

//
// stringify_compact_element: writes a property of a compact object as an element, or as one per
// item for an array. `separate` is whether the content around it is indented, which puts each
// item on a line of its own.
//
pub fn stringify_compact_element(
    rt: *Runtime,
    stringifier: *Stringifier,
    name: Value,
    given: Value,
    separate: bool,
) Thrown!void {
    try stack_limit.check_stack(rt);
    const value = try text_format.unwrap_boxed_primitive(rt, given);
    if (!value_module.is_object(value) or date_module.is_date(value)) {
        return stringify_compact_leaf(rt, stringifier, name, value);
    }
    try mark_visiting(rt, stringifier, value);
    if (object.is_array(value)) {
        try stringify_compact_array(rt, stringifier, name, value, separate);
    } else {
        try stringify_compact_object(rt, stringifier, name, value);
    }
    _ = stringifier.visiting.pop();
}

//
// stringify_compact_array: writes an element per item that is not left out.
//
pub fn stringify_compact_array(
    rt: *Runtime,
    stringifier: *Stringifier,
    name: Value,
    list: Value,
    separate: bool,
) Thrown!void {
    var first = true;
    var index: u64 = 0;
    while (index < try node_shared.array_length(rt, list)) : (index += 1) {
        const given = try node_shared.array_at(rt, list, index);
        const item = try text_format.unwrap_boxed_primitive(rt, given);
        if (text_format.is_skipped(item)) {
            continue;
        }
        if (object.is_array(item)) {
            return text_format.throw_named(
                rt,
                "XML.stringify: nested arrays cannot be represented (element '",
                name,
                "')",
            );
        }
        if (!first and separate) {
            newline(rt, stringifier);
        }
        first = false;
        try stringify_compact_element(rt, stringifier, name, item, separate);
    }
}

//
// stringify_compact_leaf: writes a value that is no object as <name>text</name> or <name/>.
//
pub fn stringify_compact_leaf(
    rt: *Runtime,
    stringifier: *Stringifier,
    name: Value,
    value: Value,
) Thrown!void {
    try check_name(rt, name, "element");
    const builder = &stringifier.builder;
    switch (try scalar(rt, value, "element content")) {
        .skip => {},
        .empty => append_empty_element(rt, stringifier, name),
        .text => |text| {
            if (string.length_of(text) == 0) {
                append_empty_element(rt, stringifier, name);
                return;
            }
            errors.append_text(rt, builder, "<");
            errors.append_string(rt, builder, name);
            errors.append_text(rt, builder, ">");
            try append_escaped(rt, stringifier, text, false);
            append_end_tag(rt, stringifier, name);
        },
    }
}

//
// What a compact object holds besides its attributes.
//
pub const Content = struct {
    //
    // Whether it has a child element to write.
    //
    has_elements: bool,

    //
    // Whether it has a text that is not empty.
    //
    has_text: bool,
};

//
// stringify_compact_object: writes an object as <name @attributes>children #text</name>.
//
pub fn stringify_compact_object(
    rt: *Runtime,
    stringifier: *Stringifier,
    name: Value,
    value: Value,
) Thrown!void {
    try check_name(rt, name, "element");
    const builder = &stringifier.builder;
    errors.append_text(rt, builder, "<");
    errors.append_string(rt, builder, name);
    const content = try stringify_compact_attributes(rt, stringifier, value);
    if (!content.has_elements and !content.has_text) {
        errors.append_text(rt, builder, "/>");
        return;
    }
    errors.append_text(rt, builder, ">");

    // The child elements and the text, in the order of the keys.
    const pretty = stringifier.space != .minified and !content.has_text;
    if (pretty) {
        stringifier.indent += 1;
    }
    const keys = try object.own_property_keys(rt, value);
    var position: u64 = 0;
    while (try text_format.next_key(rt, value, keys, &position)) |key| {
        const child = try object.get_property(rt, value, key);
        const child_name = object.key_to_value(rt, key);
        if (text_format.is_skipped(child) or starts_with(rt, child_name, '@')) {
            continue;
        }
        if (string.equals_latin1(rt, child_name, "#text")) {
            switch (try scalar(rt, child, "#text")) {
                .skip, .empty => {},
                .text => |text| try append_escaped(rt, stringifier, text, false),
            }
            continue;
        }
        if (!try has_output(rt, child)) {
            continue;
        }
        if (pretty) {
            newline(rt, stringifier);
        }
        try stringify_compact_element(rt, stringifier, child_name, child, pretty);
    }
    if (pretty) {
        stringifier.indent -= 1;
        newline(rt, stringifier);
    }
    append_end_tag(rt, stringifier, name);
}

//
// Writes the attributes of a compact object, whose keys start with @, and returns what content
// follows them.
//
pub fn stringify_compact_attributes(
    rt: *Runtime,
    stringifier: *Stringifier,
    value: Value,
) Thrown!Content {
    var content: Content = .{
        .has_elements = false,
        .has_text = false,
    };
    const keys = try object.own_property_keys(rt, value);
    var position: u64 = 0;
    while (try text_format.next_key(rt, value, keys, &position)) |key| {
        const child = try object.get_property(rt, value, key);
        if (text_format.is_skipped(child)) {
            continue;
        }
        const name = object.key_to_value(rt, key);
        if (starts_with(rt, name, '@')) {
            switch (try scalar(rt, child, "an attribute value")) {
                .skip, .empty => {},
                .text => |text| {
                    const plain = string.substring(rt, name, 1, string.length_of(name));
                    try append_attribute(rt, stringifier, plain, text);
                },
            }
        } else if (string.equals_latin1(rt, name, "#text")) {
            switch (try scalar(rt, child, "#text")) {
                .skip, .empty => {},
                .text => |text| {
                    if (string.length_of(text) > 0) {
                        content.has_text = true;
                    }
                },
            }
        } else if (starts_with(rt, name, '#')) {
            return text_format.throw_named(
                rt,
                "XML.stringify: unknown key '",
                name,
                "' (keys starting with '#' are reserved; text content is \"#text\")",
            );
        } else if (try has_output(rt, child)) {
            content.has_elements = true;
        }
    }
    return content;
}

//
// scalar: the text of a value that is no element. `what` names its place in the Error for a
// value that has none.
//
pub fn scalar(rt: *Runtime, given: Value, what: []const u8) Thrown!Scalar {
    const value = try text_format.unwrap_boxed_primitive(rt, given);
    if (text_format.is_skipped(value)) {
        return .skip;
    }
    if (value == null_value) {
        return .empty;
    }
    if (!value_module.is_object(value)) {
        return .{ .text = try conversions.to_string(rt, value) };
    }
    if (date_module.is_date(value)) {
        if (std.math.isNan(try date_module.this_time_value(rt, value))) {
            return text_format.throw_plain(
                rt,
                "XML.stringify cannot serialize an invalid Date",
            );
        }
        const call: NativeCall = .{
            .callee = undefined_value,
            .this = value,
            .arguments = &.{},
            .new_target = undefined_value,
        };
        return .{ .text = try date_module.to_iso_string(rt, &call) };
    }
    var message: MessageText = .empty;
    defer message.deinit(node_url.allocator_of(rt));
    errors.append_text(rt, &message, "XML.stringify: ");
    errors.append_text(rt, &message, what);
    errors.append_text(rt, &message, " must be a string, number, boolean, bigint, Date, or null");
    return errors.throw_built(rt, .@"error", &message);
}

//
// check_name: throws an Error for a name that is not one in XML. `what` says what it names.
//
pub fn check_name(rt: *Runtime, name: Value, what: []const u8) Thrown!void {
    const units = string.units_of(rt, name);
    const length = string.units_length(units);
    var valid = length > 0;
    var index: usize = 0;
    while (valid and index < length) {
        const read = text_format.code_point_at(units, index);
        if (index == 0) {
            valid = is_name_start_char(read.value);
        } else {
            valid = is_name_char(read.value);
        }
        index += read.width;
    }
    if (valid) {
        return;
    }
    var message: MessageText = .empty;
    defer message.deinit(node_url.allocator_of(rt));
    errors.append_text(rt, &message, "XML.stringify: '");
    errors.append_string(rt, &message, name);
    errors.append_text(rt, &message, "' is not a valid XML ");
    errors.append_text(rt, &message, what);
    errors.append_text(rt, &message, " name");
    return errors.throw_built(rt, .@"error", &message);
}

//
// Throws the Error for a character XML cannot hold.
//
pub fn throw_character(rt: *Runtime, character: u21) Thrown {
    var buffer: [80]u8 = undefined;
    const message = std.fmt.bufPrint(
        &buffer,
        "XML.stringify: XML cannot represent the character U+{X:0>4}",
        .{character},
    ) catch unreachable;
    return text_format.throw_plain(rt, message);
}

//
// append_empty_element: <name/>.
//
pub fn append_empty_element(rt: *Runtime, stringifier: *Stringifier, name: Value) void {
    errors.append_text(rt, &stringifier.builder, "<");
    errors.append_string(rt, &stringifier.builder, name);
    errors.append_text(rt, &stringifier.builder, "/>");
}

//
// append_end_tag: </name>.
//
pub fn append_end_tag(rt: *Runtime, stringifier: *Stringifier, name: Value) void {
    errors.append_text(rt, &stringifier.builder, "</");
    errors.append_string(rt, &stringifier.builder, name);
    errors.append_text(rt, &stringifier.builder, ">");
}

//
// append_attribute: ` name="value"`.
//
pub fn append_attribute(
    rt: *Runtime,
    stringifier: *Stringifier,
    name: Value,
    value: Value,
) Thrown!void {
    try check_name(rt, name, "attribute");
    errors.append_text(rt, &stringifier.builder, " ");
    errors.append_string(rt, &stringifier.builder, name);
    errors.append_text(rt, &stringifier.builder, "=\"");
    try append_escaped(rt, stringifier, value, true);
    errors.append_text(rt, &stringifier.builder, "\"");
}

//
// append_escaped: writes a text with the characters escaped that a parser would read otherwise:
// & < > and a carriage return, and in an attribute's value " and a tab or line feed too.
//
pub fn append_escaped(
    rt: *Runtime,
    stringifier: *Stringifier,
    text: Value,
    in_attribute: bool,
) Thrown!void {
    const builder = &stringifier.builder;
    const units = string.units_of(rt, text);
    const length = string.units_length(units);
    var index: usize = 0;
    while (index < length) {
        const read = text_format.code_point_at(units, index);
        index += read.width;
        if (escape_of(read.value, in_attribute)) |escape| {
            errors.append_text(rt, builder, escape);
            continue;
        }
        if (!is_xml_char(read.value)) {
            return throw_character(rt, read.value);
        }
        var bytes: [4]u8 = undefined;
        const count = std.unicode.utf8Encode(read.value, &bytes) catch unreachable;
        errors.append_text(rt, builder, bytes[0..count]);
    }
}

//
// Returns the reference append_escaped writes for a character, or null for one written as it is.
//
pub fn escape_of(character: u21, in_attribute: bool) ?[]const u8 {
    switch (character) {
        '&' => return "&amp;",
        '<' => return "&lt;",
        '>' => return "&gt;",
        '\r' => return "&#xD;",
        else => {},
    }
    if (!in_attribute) {
        return null;
    }
    return switch (character) {
        '"' => "&quot;",
        '\t' => "&#x9;",
        '\n' => "&#xA;",
        else => null,
    };
}

//
// newline: a line break and the indentation of the next line.
//
pub fn newline(rt: *Runtime, stringifier: *Stringifier) void {
    const builder = &stringifier.builder;
    switch (stringifier.space) {
        .minified => {},
        .number => |count| {
            errors.append_text(rt, builder, "\n");
            for (0..stringifier.indent * count) |_| {
                errors.append_text(rt, builder, " ");
            }
        },
        .text => |text| {
            errors.append_text(rt, builder, "\n");
            for (0..stringifier.indent) |_| {
                errors.append_string(rt, builder, text);
            }
        },
    }
}

//
// is_xml_char: whether XML's Char holds a code point.
//
pub fn is_xml_char(character: u21) bool {
    return switch (character) {
        0x9, 0xa, 0xd, 0x20...0xd7ff, 0xe000...0xfffd, 0x10000...0x10ffff => true,
        else => false,
    };
}

//
// is_name_start_char: whether a name can start with a code point.
//
pub fn is_name_start_char(character: u21) bool {
    return switch (character) {
        ':', '_', 'A'...'Z', 'a'...'z' => true,
        0xc0...0xd6, 0xd8...0xf6, 0xf8...0x2ff, 0x370...0x37d, 0x37f...0x1fff => true,
        0x200c...0x200d, 0x2070...0x218f, 0x2c00...0x2fef, 0x3001...0xd7ff => true,
        0xf900...0xfdcf, 0xfdf0...0xfffd, 0x10000...0xeffff => true,
        else => false,
    };
}

//
// is_name_char: whether a name can hold a code point after its first.
//
pub fn is_name_char(character: u21) bool {
    return switch (character) {
        '-', '.', '0'...'9', 0xb7, 0x300...0x36f, 0x203f...0x2040 => true,
        else => is_name_start_char(character),
    };
}

test {
    _ = @import("bun-xml.test.zig");
}
