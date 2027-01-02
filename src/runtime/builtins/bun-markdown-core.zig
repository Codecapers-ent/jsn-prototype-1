//
// Parses Markdown with the C library md4c and writes it as HTML, for Bun.markdown: the calls into
// md4c's parser, the heading ids every renderer shares (Bun's src/md/helpers.rs), the decoding of
// entities and the HTML renderer (Bun's src/md/html_renderer.rs). It knows nothing of the
// runtime: bun-markdown.zig reads JavaScript's options and makes JavaScript's values.
//

const std = @import("std");

const Allocator = std.mem.Allocator;
const ArrayList = std.ArrayList;

//
// What a renderer may end a parse with: memory ran out, or a program's callback threw.
//
pub const RenderError = error{ OutOfMemory, Thrown };

//
// What a parse ends with: what the renderer ended it with, or an input md4c's offsets can't
// address.
//
pub const ParseError = RenderError || error{InputTooLarge};

//
// The most bytes of input a parse takes, Bun's MAX_INPUT_LEN: the offsets are u32, less the
// bytes Bun's parser looks ahead.
//
pub const max_input_length: u64 = std.math.maxInt(u32) - max_lookahead;

//
// The bytes Bun's parser looks ahead, its MAX_LOOKAHEAD.
//
pub const max_lookahead: u32 = 9;

//
// A block of a document, numbered as md4c's MD_BLOCKTYPE.
//
pub const BlockType = enum(c_uint) {
    doc,
    quote,
    ul,
    ol,
    li,
    hr,
    h,
    code,
    html,
    p,
    table,
    thead,
    tbody,
    tr,
    th,
    td,
};

//
// A span inside a block, numbered as md4c's MD_SPANTYPE, without those of the extensions Bun's
// parser doesn't have, which are never turned on.
//
pub const SpanType = enum(c_uint) {
    em = 0,
    strong = 1,
    a = 2,
    img = 3,
    code = 4,
    del = 6,
    latexmath = 7,
    latexmath_display = 8,
    wikilink = 9,
    u = 10,
};

//
// A kind of text, numbered as md4c's MD_TEXTTYPE.
//
pub const TextType = enum(c_uint) {
    normal,
    null_char,
    br,
    softbr,
    entity,
    code,
    html,
    latexmath,
};

//
// md4c's MD_ATTRIBUTE: text outside the flow, such as a link's address, in parts that are plain
// text, entities or null characters. md4c has taken its backslash escapes out already.
//
pub const Attribute = extern struct {
    text: ?[*]const u8 = null,
    size: c_uint = 0,
    substr_types: ?[*]const TextType = null,
    substr_offsets: ?[*]const c_uint = null,
};

//
// md4c's details of a block that are read here, by md4c.h's names.
//
pub const OlDetail = extern struct { start: c_uint, is_tight: c_int, mark_delimiter: u8 };
pub const LiDetail = extern struct { is_task: c_int, task_mark: u8, task_mark_offset: c_uint };
pub const HDetail = extern struct { level: c_uint };
pub const CodeDetail = extern struct { info: Attribute, lang: Attribute, fence_char: u8 };
pub const TdDetail = extern struct { alignment: c_uint };

//
// md4c's details of a span, by md4c.h's names.
//
pub const ADetail = extern struct { href: Attribute, title: Attribute, is_autolink: c_int };
pub const ImgDetail = extern struct { src: Attribute, title: Attribute };
pub const WikilinkDetail = extern struct { target: Attribute };

//
// md4c's MD_PARSER: the flags and the functions a parse calls.
//
pub const Parser = extern struct {
    abi_version: c_uint = 0,
    flags: c_uint,
    enter_block: *const fn (BlockType, ?*anyopaque, ?*anyopaque) callconv(.c) c_int,
    leave_block: *const fn (BlockType, ?*anyopaque, ?*anyopaque) callconv(.c) c_int,
    enter_span: *const fn (SpanType, ?*anyopaque, ?*anyopaque) callconv(.c) c_int,
    leave_span: *const fn (SpanType, ?*anyopaque, ?*anyopaque) callconv(.c) c_int,
    text: *const fn (TextType, [*]const u8, c_uint, ?*anyopaque) callconv(.c) c_int,
    debug_log: ?*const fn ([*:0]const u8, ?*anyopaque) callconv(.c) void = null,
    syntax: ?*const fn () callconv(.c) void = null,
};

//
// md4c's ENTITY: a named entity and its one or two code points, the second 0 when it has one.
//
pub const Entity = extern struct { name: [*:0]const u8, codepoints: [2]c_uint };

//
// md4c's parser, and the entity table its release carries.
//
pub extern fn md_parse(
    text: [*]const u8,
    size: c_uint,
    parser: *const Parser,
    userdata: ?*anyopaque,
) c_int;
pub extern fn entity_lookup(name: [*]const u8, name_size: usize) ?*const Entity;

//
// A block as Bun's renderers take it: `data` is a heading's level, an ordered list's start, an
// item's task mark (0 when it is no task) or a cell's alignment, and `language` is the first word
// after a code block's fence.
//
pub const Block = struct {
    kind: BlockType,
    data: u32 = 0,
    language: Attribute = .{},
};

//
// How a link was written: `[text](href)`, `<href>`, or a bare address the autolinks options find.
//
pub const Autolink = enum { none, angle, permissive };

//
// A span as Bun's renderers take it.
//
pub const Span = struct {
    kind: SpanType,
    href: Attribute = .{},
    title: Attribute = .{},
    autolink: Autolink = .none,
    // The bytes md4c put before the address of an autolink, "mailto:" or "http://".
    added: usize = 0,
};

//
// Bun's options of a parse, with its defaults (src/md/root.rs).
//
pub const Options = struct {
    tables: bool = true,
    strikethrough: bool = true,
    tasklists: bool = true,
    permissive_autolinks: bool = false,
    permissive_url_autolinks: bool = false,
    permissive_www_autolinks: bool = false,
    permissive_email_autolinks: bool = false,
    hard_soft_breaks: bool = false,
    wiki_links: bool = false,
    underline: bool = false,
    latex_math: bool = false,
    collapse_whitespace: bool = false,
    permissive_atx_headers: bool = false,
    no_indented_code_blocks: bool = false,
    no_html_blocks: bool = false,
    no_html_spans: bool = false,
    tag_filter: bool = false,
    heading_ids: bool = false,
    autolink_headings: bool = false,
};

//
// The flags of md4c's parser for `options`, as Options::to_flags gives them to Bun's. Bun 1.4.5
// reads hardSoftBreaks, underline, latexMath and collapseWhitespace, and its parser does nothing
// for them, so md4c isn't told of them either.
//
pub fn flags_of(options: Options) u32 {
    const every = options.permissive_autolinks;
    const pairs = [_]struct { u32, bool }{
        .{ 0x0002, options.permissive_atx_headers },
        .{ 0x0004, options.permissive_url_autolinks or every },
        .{ 0x0008, options.permissive_email_autolinks or every },
        .{ 0x0010, options.no_indented_code_blocks },
        .{ 0x0020, options.no_html_blocks },
        .{ 0x0040, options.no_html_spans },
        .{ 0x0100, options.tables },
        .{ 0x0200, options.strikethrough },
        .{ 0x0400, options.permissive_www_autolinks or every },
        .{ 0x0800, options.tasklists },
        .{ 0x2000, options.wiki_links },
    };
    var flags: u32 = 0;
    for (pairs) |pair| {
        if (pair[1]) {
            flags |= pair[0];
        }
    }
    return flags;
}

//
// What md4c's functions are handed during one parse: the renderer, the allocator its functions
// take as an argument, the source, the error that ended the parse early, the place in the source
// after the last text, how the open autolink was written, whether a table's cell is open and a
// text of one with its bars unescaped. md4c passes on one pointer only, so the allocator travels
// here for the length of the parse.
//
pub fn Session(comptime Renderer: type) type {
    return struct {
        const Self = @This();

        renderer: *Renderer,
        gpa: Allocator,
        source: []const u8,
        failure: ?RenderError = null,
        cursor: usize = 0,
        autolink: Written = .{},
        in_cell: bool = false,
        unescaped: ArrayList(u8) = .empty,

        //
        // Keeps the error a renderer's function ended with, and tells md4c to stop for it, which
        // md4c does everywhere only for a number below zero.
        //
        pub fn finish(self: *Self, result: RenderError!void) c_int {
            result catch |failure| {
                self.failure = failure;
                return -1;
            };
            return 0;
        }

        //
        // md4c's enter_block.
        //
        pub fn enter_block(
            kind: BlockType,
            detail: ?*anyopaque,
            userdata: ?*anyopaque,
        ) callconv(.c) c_int {
            const self: *Self = @ptrCast(@alignCast(userdata.?));
            self.in_cell = kind == .th or kind == .td;
            return self.finish(self.renderer.enter_block(self.gpa, block_of(kind, detail)));
        }

        //
        // md4c's leave_block.
        //
        pub fn leave_block(
            kind: BlockType,
            detail: ?*anyopaque,
            userdata: ?*anyopaque,
        ) callconv(.c) c_int {
            const self: *Self = @ptrCast(@alignCast(userdata.?));
            self.in_cell = false;
            return self.finish(self.renderer.leave_block(self.gpa, block_of(kind, detail)));
        }

        //
        // md4c's enter_span.
        //
        pub fn enter_span(
            kind: SpanType,
            detail: ?*anyopaque,
            userdata: ?*anyopaque,
        ) callconv(.c) c_int {
            const self: *Self = @ptrCast(@alignCast(userdata.?));
            var span = span_of(kind, detail);
            if (span.autolink != .none) {
                self.autolink = classify_autolink(self.source, self.cursor, text_of(span.href));
                span.autolink = self.autolink.autolink;
                span.added = self.autolink.added;
            }
            return self.finish(self.renderer.enter_span(self.gpa, span));
        }

        //
        // md4c's leave_span.
        //
        pub fn leave_span(
            kind: SpanType,
            detail: ?*anyopaque,
            userdata: ?*anyopaque,
        ) callconv(.c) c_int {
            const self: *Self = @ptrCast(@alignCast(userdata.?));
            var span = span_of(kind, detail);
            if (span.autolink != .none) {
                span.autolink = self.autolink.autolink;
                span.added = self.autolink.added;
            } else if (std.mem.startsWith(u8, self.source[self.cursor..], "](")) {
                self.pass(text_of(span.href));
            }
            return self.finish(self.renderer.leave_span(self.gpa, span));
        }

        //
        // md4c's text.
        //
        pub fn text(
            kind: TextType,
            content: [*]const u8,
            size: c_uint,
            userdata: ?*anyopaque,
        ) callconv(.c) c_int {
            const self: *Self = @ptrCast(@alignCast(userdata.?));
            const bytes = content[0..size];
            self.pass(bytes);
            var own_kind = kind;
            if (kind == .entity and !is_known_entity(bytes)) {
                own_kind = .normal;
            }
            return self.finish(self.render_text(own_kind, bytes));
        }

        //
        // Hands a text to the renderer. In a cell `\|` is a bar in code and HTML too, where md4c
        // leaves the backslash (the loop over the cells in Bun's src/md/render_blocks.rs).
        //
        pub fn render_text(self: *Self, kind: TextType, bytes: []const u8) RenderError!void {
            const verbatim = kind == .code or kind == .html;
            if (!self.in_cell or !verbatim or std.mem.find(u8, bytes, "\\|") == null) {
                return self.renderer.text(self.gpa, kind, bytes);
            }
            self.unescaped.clearRetainingCapacity();
            for (bytes, 0..) |byte, index| {
                const escapes = byte == '\\' and index + 1 < bytes.len and bytes[index + 1] == '|';
                if (!escapes) {
                    try self.unescaped.append(self.gpa, byte);
                }
            }
            return self.renderer.text(self.gpa, kind, self.unescaped.items);
        }

        //
        // Moves the cursor after `bytes` when they stand in the source after it.
        //
        pub fn pass(self: *Self, bytes: []const u8) void {
            const first = offset_in(self.source, bytes) orelse return;
            self.cursor = @max(self.cursor, first + bytes.len);
        }
    };
}

//
// Parses `source`, without the byte order mark it may start with, and calls `renderer` for each
// block, span and text in order. `source` outlives the parse.
//
pub fn parse(
    comptime Renderer: type,
    gpa: Allocator,
    source: []const u8,
    options: Options,
    renderer: *Renderer,
) ParseError!void {
    const input = skip_byte_order_mark(source);
    if (input.len > max_input_length) {
        return error.InputTooLarge;
    }
    const Own = Session(Renderer);
    var session: Own = .{ .renderer = renderer, .gpa = gpa, .source = input };
    defer session.unescaped.deinit(gpa);
    const parser: Parser = .{
        .flags = flags_of(options),
        .enter_block = Own.enter_block,
        .leave_block = Own.leave_block,
        .enter_span = Own.enter_span,
        .leave_span = Own.leave_span,
        .text = Own.text,
    };
    const status = md_parse(input.ptr, @intCast(input.len), &parser, &session);
    if (session.failure) |failure| {
        return failure;
    }
    if (status != 0) {
        return error.OutOfMemory;
    }
}

//
// `text` without the UTF-8 byte order mark at its start.
//
pub fn skip_byte_order_mark(text: []const u8) []const u8 {
    if (std.mem.startsWith(u8, text, "\xef\xbb\xbf")) {
        return text[3..];
    }
    return text;
}

//
// The block md4c describes with `detail`.
//
pub fn block_of(kind: BlockType, detail: ?*anyopaque) Block {
    switch (kind) {
        .ol => {
            const given: *const OlDetail = @ptrCast(@alignCast(detail.?));
            return .{ .kind = kind, .data = given.start };
        },
        .li => {
            const given: *const LiDetail = @ptrCast(@alignCast(detail.?));
            if (given.is_task == 0) {
                return .{ .kind = kind };
            }
            return .{ .kind = kind, .data = given.task_mark };
        },
        .h => {
            const given: *const HDetail = @ptrCast(@alignCast(detail.?));
            return .{ .kind = kind, .data = given.level };
        },
        .code => {
            const given: *const CodeDetail = @ptrCast(@alignCast(detail.?));
            if (given.fence_char == 0) {
                return .{ .kind = kind };
            }
            return .{ .kind = kind, .language = given.lang };
        },
        .th, .td => {
            const given: *const TdDetail = @ptrCast(@alignCast(detail.?));
            return .{ .kind = kind, .data = given.alignment };
        },
        else => return .{ .kind = kind },
    }
}

//
// The span md4c describes with `detail`. An autolink is `permissive` until classify_autolink finds
// how it was written.
//
pub fn span_of(kind: SpanType, detail: ?*anyopaque) Span {
    switch (kind) {
        .a => {
            const given: *const ADetail = @ptrCast(@alignCast(detail.?));
            var span: Span = .{ .kind = kind, .href = given.href, .title = given.title };
            if (given.is_autolink != 0) {
                span.autolink = .permissive;
            }
            return span;
        },
        .img => {
            const given: *const ImgDetail = @ptrCast(@alignCast(detail.?));
            return .{ .kind = kind, .href = given.src, .title = given.title };
        },
        .wikilink => {
            const given: *const WikilinkDetail = @ptrCast(@alignCast(detail.?));
            return .{ .kind = kind, .href = given.target };
        },
        else => return .{ .kind = kind },
    }
}

//
// How an autolink was written, and how many bytes md4c put before its address.
//
pub const Written = struct { autolink: Autolink = .permissive, added: usize = 0 };

//
// Finds how the autolink to `href` was written. md4c hands over the address in the source, or a
// copy of it, after the "mailto:" or "http://" it adds or when it holds `&` or a backslash. The
// first place after `cursor`, where the last text ended, that holds a copy's address is the link.
//
pub fn classify_autolink(source: []const u8, cursor: usize, href: []const u8) Written {
    var written: Written = .{};
    var first = offset_in(source, href) orelse source.len;
    var length = href.len;
    if (first == source.len) {
        var prefix: []const u8 = "";
        for ([_][]const u8{ "mailto:", "http://" }) |added| {
            if (std.mem.startsWith(u8, href, added)) {
                prefix = added;
            }
        }
        length -= prefix.len;
        first = std.mem.findPos(u8, source, cursor, href[prefix.len..]) orelse {
            return .{ .added = prefix.len };
        };
        if (std.mem.endsWith(u8, source[cursor..first], prefix)) {
            first -= prefix.len;
            length += prefix.len;
        } else {
            written.added = prefix.len;
        }
    }
    const end = first + length;
    if (first > 0 and end < source.len and source[first - 1] == '<' and source[end] == '>') {
        written.autolink = .angle;
    }
    return written;
}

//
// Where `bytes` stand in `source`, or null when they are no part of its memory.
//
pub fn offset_in(source: []const u8, bytes: []const u8) ?usize {
    const start = @intFromPtr(source.ptr);
    const address = @intFromPtr(bytes.ptr);
    if (address < start or address + bytes.len > start + source.len) {
        return null;
    }
    return address - start;
}

//
// The whole text of an attribute, its entities as they were written.
//
pub fn text_of(attribute: Attribute) []const u8 {
    const text = attribute.text orelse return "";
    return text[0..attribute.size];
}

//
// The name of a cell's alignment, or null for the default one (alignment_name).
//
pub fn alignment_name(data: u32) ?[]const u8 {
    return switch (data) {
        1 => "left",
        2 => "center",
        3 => "right",
        else => null,
    };
}

//
// Whether a task's mark is a checked one (is_task_checked).
//
pub fn is_task_checked(mark: u32) bool {
    return mark != 0 and mark != ' ';
}

//
// The code point of a numeric character reference, or null for other text
// (parse_entity_codepoint).
//
pub fn parse_entity_codepoint(entity: []const u8) ?u21 {
    if (entity.len < 4 or entity[0] != '&' or entity[1] != '#') {
        return null;
    }
    var code_point: u32 = 0;
    if (entity[2] == 'x' or entity[2] == 'X') {
        for (entity[3..]) |byte| {
            if (byte == ';') {
                break;
            }
            const digit = std.fmt.charToDigit(byte, 16) catch 0;
            code_point = code_point *% 16 +% digit;
        }
    } else {
        for (entity[2..]) |byte| {
            if (byte == ';') {
                break;
            }
            code_point = code_point *% 10 +% (byte -% '0');
        }
    }
    const surrogate = code_point >= 0xd800 and code_point <= 0xdfff;
    if (code_point == 0 or code_point > 0x10ffff or surrogate) {
        return 0xfffd;
    }
    return @intCast(code_point);
}

//
// The UTF-8 bytes of an entity, written into `out`, or null for an unknown one
// (decode_entity_to_utf8).
//
pub fn decode_entity(entity: []const u8, out: *[8]u8) ?[]const u8 {
    if (parse_entity_codepoint(entity)) |code_point| {
        return out[0..encode(code_point, out[0..4])];
    }
    const found = entity_lookup(entity.ptr, entity.len) orelse return null;
    var length: usize = encode(@intCast(found.codepoints[0]), out[0..4]);
    if (found.codepoints[1] != 0) {
        var second: [4]u8 = undefined;
        const more = encode(@intCast(found.codepoints[1]), &second);
        @memcpy(out[length..][0..more], second[0..more]);
        length += more;
    }
    return out[0..length];
}

//
// Whether an entity has a meaning: to Bun's parser a name that no entity has is plain text.
//
pub fn is_known_entity(entity: []const u8) bool {
    var bytes: [8]u8 = undefined;
    return decode_entity(entity, &bytes) != null;
}

//
// Writes the UTF-8 bytes of a code point that is no surrogate, and returns how many there are.
//
pub fn encode(code_point: u21, out: *[4]u8) usize {
    return std.unicode.utf8Encode(code_point, out) catch unreachable;
}

//
// The ids of a document's headings, for every renderer (HeadingIdTracker): it collects a
// heading's text, makes its id of it, and counts the ids so that no two are the same.
//
pub const HeadingIdTracker = struct {
    enabled: bool,
    in_heading: bool = false,
    text: ArrayList(u8) = .empty,
    counts: std.StringHashMapUnmanaged(u32) = .empty,

    //
    // Frees the text and the counts with their keys.
    //
    pub fn deinit(self: *HeadingIdTracker, gpa: Allocator) void {
        self.text.deinit(gpa);
        var keys = self.counts.keyIterator();
        while (keys.next()) |key| {
            gpa.free(key.*);
        }
        self.counts.deinit(gpa);
    }

    //
    // Starts a heading.
    //
    pub fn enter_heading(self: *HeadingIdTracker) void {
        if (self.enabled) {
            self.in_heading = true;
        }
    }

    //
    // Adds a text inside a heading to what its id is made of, leaving out HTML tags.
    //
    pub fn track_text(
        self: *HeadingIdTracker,
        gpa: Allocator,
        kind: TextType,
        content: []const u8,
    ) Allocator.Error!void {
        if (!self.in_heading) {
            return;
        }
        switch (kind) {
            .null_char => try self.text.appendSlice(gpa, "\xef\xbf\xbd"),
            .br, .softbr => try self.text.append(gpa, ' '),
            .html => {},
            .entity => {
                var bytes: [8]u8 = undefined;
                try self.text.appendSlice(gpa, decode_entity(content, &bytes) orelse content);
            },
            else => try self.text.appendSlice(gpa, content),
        }
    }

    //
    // Ends a heading and returns its id, which stands until clear_after_heading, or null when the
    // headings get no ids.
    //
    pub fn leave_heading(self: *HeadingIdTracker, gpa: Allocator) Allocator.Error!?[]const u8 {
        if (!self.enabled) {
            return null;
        }
        self.in_heading = false;
        return try generate_slug(gpa, &self.text, &self.counts);
    }

    //
    // Drops the text of the heading that ended.
    //
    pub fn clear_after_heading(self: *HeadingIdTracker) void {
        self.text.clearRetainingCapacity();
    }
};

//
// Makes the id GitHub gives a heading of its text, in place, with -N after one that `counts`
// holds already (generate_slug).
//
pub fn generate_slug(
    gpa: Allocator,
    text: *ArrayList(u8),
    counts: *std.StringHashMapUnmanaged(u32),
) Allocator.Error![]const u8 {
    const bytes = text.items;
    var length: usize = 0;
    var after_hyphen = true;
    for (bytes) |byte| {
        switch (byte) {
            'A'...'Z', 'a'...'z', '0'...'9' => {
                bytes[length] = std.ascii.toLower(byte);
                length += 1;
                after_hyphen = false;
            },
            '-', ' ' => {
                if (!after_hyphen) {
                    bytes[length] = '-';
                    length += 1;
                    after_hyphen = true;
                }
            },
            else => {},
        }
    }
    while (length > 0 and bytes[length - 1] == '-') {
        length -= 1;
    }
    if (counts.getPtr(bytes[0..length])) |count| {
        count.* += 1;
        text.shrinkRetainingCapacity(length);
        try text.print(gpa, "-{d}", .{count.*});
        return text.items;
    }
    const key = try gpa.dupe(u8, bytes[0..length]);
    errdefer gpa.free(key);
    try counts.put(gpa, key, 0);
    return bytes[0..length];
}

//
// Writes a document as HTML (HtmlRenderer).
//
pub const HtmlRenderer = struct {
    out: ArrayList(u8) = .empty,
    image_nesting_level: u32 = 0,
    tag_filter: bool,
    autolink_headings: bool,
    heading: ArrayList(u8) = .empty,
    tracker: HeadingIdTracker,

    //
    // A renderer with the options that are its own.
    //
    pub fn init(options: Options) HtmlRenderer {
        return .{
            .tag_filter = options.tag_filter,
            .autolink_headings = options.autolink_headings,
            .tracker = .{ .enabled = options.heading_ids },
        };
    }

    //
    // Frees the output and every buffer.
    //
    pub fn deinit(self: *HtmlRenderer, gpa: Allocator) void {
        self.out.deinit(gpa);
        self.heading.deinit(gpa);
        self.tracker.deinit(gpa);
    }

    //
    // Writes what stands before a block's content.
    //
    pub fn enter_block(self: *HtmlRenderer, gpa: Allocator, block: Block) RenderError!void {
        switch (block.kind) {
            .doc => {},
            .quote => try self.write_line(gpa, "<blockquote>\n"),
            .ul => try self.write_line(gpa, "<ul>\n"),
            .ol => {
                if (block.data == 1) {
                    try self.write_line(gpa, "<ol>\n");
                    return;
                }
                try self.ensure_newline(gpa);
                try self.target().print(gpa, "<ol start=\"{d}\">\n", .{block.data});
            },
            .li => {
                if (block.data == 0) {
                    try self.write(gpa, "<li>");
                    return;
                }
                try self.write(gpa, "<li class=\"task-list-item\">");
                try self.write(gpa, "<input type=\"checkbox\" class=\"task-list-item-checkbox\"");
                if (is_task_checked(block.data)) {
                    try self.write(gpa, " disabled checked>");
                } else {
                    try self.write(gpa, " disabled>");
                }
            },
            .hr => try self.write_line(gpa, "<hr />\n"),
            .h => {
                try self.ensure_newline(gpa);
                if (self.tracker.enabled) {
                    self.tracker.enter_heading();
                } else {
                    try self.target().print(gpa, "<h{d}>", .{block.data});
                }
            },
            .code => {
                try self.write_line(gpa, "<pre><code");
                if (block.language.size > 0) {
                    try self.write(gpa, " class=\"language-");
                    try self.write_attribute(gpa, block.language);
                    try self.write(gpa, "\"");
                }
                try self.write(gpa, ">");
            },
            .html => try self.ensure_newline(gpa),
            .p => try self.write_line(gpa, "<p>"),
            .table => try self.write_line(gpa, "<table>\n"),
            .thead => try self.write(gpa, "<thead>\n"),
            .tbody => try self.write(gpa, "<tbody>\n"),
            .tr => try self.write(gpa, "<tr>"),
            .th, .td => {
                try self.write(gpa, "<");
                try self.write(gpa, @tagName(block.kind));
                if (alignment_name(block.data)) |name| {
                    try self.target().print(gpa, " align=\"{s}\"", .{name});
                }
                try self.write(gpa, ">");
            },
        }
    }

    //
    // Writes what stands after a block's content.
    //
    pub fn leave_block(self: *HtmlRenderer, gpa: Allocator, block: Block) RenderError!void {
        switch (block.kind) {
            .doc, .hr, .html => {},
            .quote => try self.write(gpa, "</blockquote>\n"),
            .ul => try self.write(gpa, "</ul>\n"),
            .ol => try self.write(gpa, "</ol>\n"),
            .li => try self.write(gpa, "</li>\n"),
            .h => try self.leave_heading(gpa, block.data),
            .code => try self.write(gpa, "</code></pre>\n"),
            .p => try self.write(gpa, "</p>\n"),
            .table => try self.write(gpa, "</table>\n"),
            .thead => try self.write(gpa, "</thead>\n"),
            .tbody => try self.write(gpa, "</tbody>\n"),
            .tr => try self.write(gpa, "</tr>\n"),
            .th => try self.write(gpa, "</th>"),
            .td => try self.write(gpa, "</td>"),
        }
    }

    //
    // Writes the end of a heading, and when the headings get ids its start and the content it
    // held back too, since the id is made of the whole content.
    //
    pub fn leave_heading(self: *HtmlRenderer, gpa: Allocator, level: u32) RenderError!void {
        const slug = try self.tracker.leave_heading(gpa) orelse {
            try self.target().print(gpa, "</h{d}>\n", .{level});
            return;
        };
        try self.out.print(gpa, "<h{d} id=\"{s}\">", .{ level, slug });
        if (self.autolink_headings) {
            try self.out.print(gpa, "<a href=\"#{s}\">", .{slug});
        }
        try self.out.appendSlice(gpa, self.heading.items);
        if (self.autolink_headings) {
            try self.out.appendSlice(gpa, "</a>");
        }
        try self.out.print(gpa, "</h{d}>\n", .{level});
        self.heading.clearRetainingCapacity();
        self.tracker.clear_after_heading();
    }

    //
    // Writes what stands before a span's content. Inside an image only its text is written, for
    // the alt attribute.
    //
    pub fn enter_span(self: *HtmlRenderer, gpa: Allocator, span: Span) RenderError!void {
        if (self.image_nesting_level > 0) {
            if (span.kind == .img) {
                self.image_nesting_level += 1;
            }
            return;
        }
        switch (span.kind) {
            .em => try self.write(gpa, "<em>"),
            .strong => try self.write(gpa, "<strong>"),
            .u => try self.write(gpa, "<u>"),
            .code => try self.write(gpa, "<code>"),
            .del => try self.write(gpa, "<del>"),
            .latexmath => try self.write(gpa, "<x-equation>"),
            .latexmath_display => try self.write(gpa, "<x-equation type=\"display\">"),
            .a => {
                try self.write(gpa, "<a href=\"");
                switch (span.autolink) {
                    .permissive => try self.write_html_escaped(gpa, text_of(span.href)),
                    .angle => try self.write_url_escaped(gpa, text_of(span.href)),
                    .none => try self.write_url(gpa, span.href),
                }
                try self.write(gpa, "\"");
                if (span.title.size > 0) {
                    try self.write(gpa, " title=\"");
                    try self.write_attribute(gpa, span.title);
                    try self.write(gpa, "\"");
                }
                try self.write(gpa, ">");
            },
            .img => {
                try self.write(gpa, "<img src=\"");
                try self.write_url(gpa, span.href);
                try self.write(gpa, "\" alt=\"");
                self.image_nesting_level += 1;
            },
            .wikilink => {
                try self.write(gpa, "<x-wikilink data-target=\"");
                try self.write_html_escaped(gpa, text_of(span.href));
                try self.write(gpa, "\">");
            },
        }
    }

    //
    // Writes what stands after a span's content.
    //
    pub fn leave_span(self: *HtmlRenderer, gpa: Allocator, span: Span) RenderError!void {
        if (self.image_nesting_level > 0) {
            if (span.kind != .img) {
                return;
            }
            self.image_nesting_level -= 1;
            if (self.image_nesting_level == 0) {
                try self.write(gpa, "\"");
                if (span.title.size > 0) {
                    try self.write(gpa, " title=\"");
                    try self.write_attribute(gpa, span.title);
                    try self.write(gpa, "\"");
                }
                try self.write(gpa, " />");
            }
            return;
        }
        switch (span.kind) {
            .em => try self.write(gpa, "</em>"),
            .strong => try self.write(gpa, "</strong>"),
            .u => try self.write(gpa, "</u>"),
            .a => try self.write(gpa, "</a>"),
            .code => try self.write(gpa, "</code>"),
            .del => try self.write(gpa, "</del>"),
            .latexmath, .latexmath_display => try self.write(gpa, "</x-equation>"),
            .wikilink => try self.write(gpa, "</x-wikilink>"),
            .img => {},
        }
    }

    //
    // Writes a text.
    //
    pub fn text(
        self: *HtmlRenderer,
        gpa: Allocator,
        kind: TextType,
        content: []const u8,
    ) RenderError!void {
        const in_image = self.image_nesting_level > 0;
        try self.tracker.track_text(gpa, kind, content);
        switch (kind) {
            .null_char => try self.write(gpa, "\xef\xbf\xbd"),
            .br, .softbr => {
                if (in_image) {
                    try self.write(gpa, " ");
                } else if (kind == .br) {
                    try self.write(gpa, "<br />\n");
                } else {
                    try self.write(gpa, "\n");
                }
            },
            .html => {
                if (self.tag_filter) {
                    try self.write_filtered(gpa, content);
                } else {
                    try self.write(gpa, content);
                }
            },
            .entity => try self.write_entity(gpa, content),
            else => try self.write_html_escaped(gpa, content),
        }
    }

    //
    // The buffer that is written to: the heading's while its id isn't known, else the output.
    //
    pub fn target(self: *HtmlRenderer) *ArrayList(u8) {
        if (self.tracker.in_heading) {
            return &self.heading;
        }
        return &self.out;
    }

    //
    // Writes bytes as they are.
    //
    pub fn write(self: *HtmlRenderer, gpa: Allocator, bytes: []const u8) RenderError!void {
        try self.target().appendSlice(gpa, bytes);
    }

    //
    // Writes bytes as they are at the start of a line.
    //
    pub fn write_line(self: *HtmlRenderer, gpa: Allocator, bytes: []const u8) RenderError!void {
        try self.ensure_newline(gpa);
        try self.write(gpa, bytes);
    }

    //
    // Ends the line when something stands on it.
    //
    pub fn ensure_newline(self: *HtmlRenderer, gpa: Allocator) RenderError!void {
        const list = self.target();
        if (list.items.len > 0 and list.items[list.items.len - 1] != '\n') {
            try list.append(gpa, '\n');
        }
    }

    //
    // Writes HTML with the `<` of each tag GitHub disallows escaped (write_html_with_tag_filter).
    //
    pub fn write_filtered(
        self: *HtmlRenderer,
        gpa: Allocator,
        content: []const u8,
    ) RenderError!void {
        var start: usize = 0;
        for (content, 0..) |byte, index| {
            if (byte == '<' and is_disallowed_tag(content[index..])) {
                try self.write(gpa, content[start..index]);
                try self.write(gpa, "&lt;");
                start = index + 1;
            }
        }
        try self.write(gpa, content[start..]);
    }

    //
    // Writes text with HTML's characters escaped.
    //
    pub fn write_html_escaped(
        self: *HtmlRenderer,
        gpa: Allocator,
        content: []const u8,
    ) RenderError!void {
        var start: usize = 0;
        while (std.mem.findAnyPos(u8, content, start, "&<>\"")) |index| {
            try self.write(gpa, content[start..index]);
            try self.write(gpa, html_escape(content[index]));
            start = index + 1;
        }
        try self.write(gpa, content[start..]);
    }

    //
    // Writes an address with each byte percent-encoded that an address can't hold.
    //
    pub fn write_url_escaped(
        self: *HtmlRenderer,
        gpa: Allocator,
        content: []const u8,
    ) RenderError!void {
        for (content) |byte| {
            if (byte == '&' or byte == '\'') {
                try self.write(gpa, html_escape(byte));
            } else if (is_url_safe(byte)) {
                try self.target().append(gpa, byte);
            } else {
                try self.target().print(gpa, "%{X:0>2}", .{byte});
            }
        }
    }

    //
    // Writes a link's address, with its entities decoded (write_url_with_escapes).
    //
    pub fn write_url(self: *HtmlRenderer, gpa: Allocator, attribute: Attribute) RenderError!void {
        var index: usize = 0;
        while (part_of(attribute, index)) |part| : (index += 1) {
            var bytes: [8]u8 = undefined;
            switch (part.kind) {
                .null_char => try self.write_url_escaped(gpa, "\xef\xbf\xbd"),
                .entity => {
                    const decoded = decode_entity(part.text, &bytes) orelse part.text;
                    try self.write_url_escaped(gpa, decoded);
                },
                else => try self.write_url_escaped(gpa, part.text),
            }
        }
    }

    //
    // Writes a title or a code block's language, with its entities decoded
    // (write_title_with_escapes and write_with_entity_decoding).
    //
    pub fn write_attribute(
        self: *HtmlRenderer,
        gpa: Allocator,
        attribute: Attribute,
    ) RenderError!void {
        var index: usize = 0;
        while (part_of(attribute, index)) |part| : (index += 1) {
            switch (part.kind) {
                .null_char => try self.write(gpa, "\xef\xbf\xbd"),
                .entity => try self.write_entity(gpa, part.text),
                else => try self.write_html_escaped(gpa, part.text),
            }
        }
    }

    //
    // Writes the text of an entity, escaped.
    //
    pub fn write_entity(self: *HtmlRenderer, gpa: Allocator, entity: []const u8) RenderError!void {
        var bytes: [8]u8 = undefined;
        try self.write_html_escaped(gpa, decode_entity(entity, &bytes) orelse entity);
    }
};

//
// One part of an attribute.
//
pub const Part = struct { kind: TextType, text: []const u8 };

//
// Part `index` of an attribute, or null after the last, whose end is the attribute's size.
//
pub fn part_of(attribute: Attribute, index: usize) ?Part {
    if (attribute.size == 0) {
        return null;
    }
    const offsets = attribute.substr_offsets.?;
    const start = offsets[index];
    if (start >= attribute.size) {
        return null;
    }
    const end = offsets[index + 1];
    return .{ .kind = attribute.substr_types.?[index], .text = attribute.text.?[start..end] };
}

//
// What stands for a character in HTML (bun_core's html_escape_entity).
//
pub fn html_escape(byte: u8) []const u8 {
    return switch (byte) {
        '&' => "&amp;",
        '<' => "&lt;",
        '>' => "&gt;",
        '"' => "&quot;",
        '\'' => "&#x27;",
        else => unreachable,
    };
}

//
// Whether a byte of an address is written as it is (URL_SAFE).
//
pub fn is_url_safe(byte: u8) bool {
    return std.ascii.isAlphanumeric(byte) or
        std.mem.findScalar(u8, "-._~:/?#@!$()*+,;=%", byte) != null;
}

//
// Whether HTML starts with a tag that GitHub's Markdown disallows (is_disallowed_tag).
//
pub fn is_disallowed_tag(content: []const u8) bool {
    if (content.len < 2 or content[0] != '<') {
        return false;
    }
    var start: usize = 1;
    if (content[1] == '/') {
        start = 2;
    }
    const disallowed = [_][]const u8{
        "title",   "textarea", "style",  "xmp",       "iframe",
        "noembed", "noframes", "script", "plaintext",
    };
    for (disallowed) |tag| {
        if (!std.ascii.startsWithIgnoreCase(content[start..], tag)) {
            continue;
        }
        const end = start + tag.len;
        if (end == content.len) {
            return true;
        }
        switch (content[end]) {
            '>', '/', ' ', '\t', '\n', '\r', 0x0b, 0x0c => return true,
            else => {},
        }
    }
    return false;
}

//
// The HTML of a Markdown text (render_to_html). Owned by the caller.
//
pub fn render_to_html(gpa: Allocator, source: []const u8, options: Options) ParseError![]u8 {
    var renderer = HtmlRenderer.init(options);
    defer renderer.deinit(gpa);
    try parse(HtmlRenderer, gpa, source, options, &renderer);
    return renderer.out.toOwnedSlice(gpa);
}

test {
    _ = @import("bun-markdown-core.test.zig");
}
