//
// Writes Markdown as text for a terminal, for Bun.markdown.ansi: colors, word wrapping, boxes
// around code and tables and links a terminal can open. A port of Bun's src/md/ansi_renderer.rs
// over the parser of bun-markdown-core.zig. It knows nothing of the runtime. An image in a local
// file is shown as its text, as Bun shows a remote one, even with kittyGraphics.
//

const std = @import("std");
const core = @import("bun-markdown-core.zig");
const highlight = @import("bun-markdown-highlight.zig");
const text_width = @import("bun-markdown-width.zig");

const Allocator = std.mem.Allocator;
const ArrayList = std.ArrayList;
const Error = core.RenderError;
const visible_width = text_width.visible_width;
const visible_index_at = text_width.visible_index_at;

//
// The escape sequences of the styles.
//
pub const reset = "\x1b[0m";
pub const bold = "\x1b[1m";
pub const dim = "\x1b[2m";
pub const italic = "\x1b[3m";
pub const underline = "\x1b[4m";
pub const strikethrough = "\x1b[9m";
pub const green = "\x1b[32m";
pub const yellow = "\x1b[33m";
pub const blue = "\x1b[34m";
pub const magenta = "\x1b[35m";
pub const cyan = "\x1b[36m";
pub const white = "\x1b[37m";

//
// The escape sequence that ends a link.
//
pub const link_end = "\x1b]8;;\x1b\\";

//
// The most columns of indentation a line starts with, so that a document nested very deep gives
// no more output than its size warrants.
//
pub const max_indent: u32 = 128;

//
// How the text looks: `columns` is where lines wrap, 0 for nowhere, and `light` whether the
// terminal's background is.
//
pub const Theme = struct {
    light: bool = false,
    columns: u16 = 80,
    colors: bool = true,
    hyperlinks: bool = false,
    kitty_graphics: bool = false,
};

//
// The parser's options Bun renders a document for a terminal with (Options::TERMINAL).
//
pub const terminal_options: core.Options = .{
    .permissive_autolinks = true,
    .wiki_links = true,
    .underline = true,
    .latex_math = true,
};

//
// The open inline styles.
//
pub const Styles = packed struct {
    em: bool = false,
    strong: bool = false,
    del: bool = false,
    u: bool = false,
    code: bool = false,

    //
    // Whether any is open.
    //
    pub fn any(self: Styles) bool {
        return self.em or self.strong or self.del or self.u or self.code;
    }
};

//
// The last space of a line that the line can still be broken at: its place in the output, the
// column after it, and the styles open there.
//
pub const SoftBreak = struct { at: usize, column: u32, styles: Styles, in_link: bool };

//
// The open link: how many link spans are open in one another, and its address, which the renderer
// owns.
//
pub const OpenLink = struct { depth: u32, href: []u8 };

//
// An open quote, list or item: a list's first number, its number of items so far or an item's
// place, and the columns it indents by.
//
pub const Container = struct {
    kind: core.BlockType,
    data: u32 = 0,
    index: u32 = 0,
    indent: u32,
};

//
// A table's cell, whose content the renderer owns.
//
pub const Cell = struct { content: []u8, alignment: u32 };

//
// A table's row.
//
pub const Row = struct { cells: []Cell, is_header: bool };

//
// What a table's box is drawn with: lines, corners, and where lines meet at the top, the bottom,
// the left, the right and inside.
//
pub const Box = struct {
    horizontal: []const u8,
    vertical: []const u8,
    top_left: []const u8,
    top_right: []const u8,
    bottom_left: []const u8,
    bottom_right: []const u8,
    top: []const u8,
    bottom: []const u8,
    left: []const u8,
    right: []const u8,
    cross: []const u8,
};

//
// The box of a terminal with colors.
//
pub const drawn_box: Box = .{
    .horizontal = "─",
    .vertical = "│",
    .top_left = "┌",
    .top_right = "┐",
    .bottom_left = "└",
    .bottom_right = "┘",
    .top = "┬",
    .bottom = "┴",
    .left = "├",
    .right = "┤",
    .cross = "┼",
};

//
// The box without colors.
//
pub const plain_box: Box = .{
    .horizontal = "-",
    .vertical = "|",
    .top_left = "+",
    .top_right = "+",
    .bottom_left = "+",
    .bottom_right = "+",
    .top = "+",
    .bottom = "+",
    .left = "+",
    .right = "+",
    .cross = "+",
};

//
// The color of a heading's level (heading_color).
//
pub fn heading_color(level: u32) []const u8 {
    return switch (level) {
        1 => magenta,
        2 => cyan,
        3 => yellow,
        4 => green,
        5 => blue,
        else => white,
    };
}

//
// What starts an inline code span (code_span_open).
//
pub fn code_span_open(light: bool) []const u8 {
    if (light) {
        return "\x1b[48;5;254m\x1b[38;5;124m";
    }
    return "\x1b[48;5;236m\x1b[38;5;215m";
}

//
// The renderer's state (AnsiRenderer).
//
pub const AnsiRenderer = struct {
    theme: Theme,
    out: ArrayList(u8) = .empty,
    containers: ArrayList(Container) = .empty,
    quote_depth: u32 = 0,
    list_indent: u32 = 0,
    styles: Styles = .{},
    link: ?OpenLink = null,
    image_depth: u32 = 0,
    image_alt: ArrayList(u8) = .empty,
    column: u32 = 0,
    soft_break: ?SoftBreak = null,
    in_code_block: bool = false,
    code: ArrayList(u8) = .empty,
    heading_level: u32 = 0,
    heading: ArrayList(u8) = .empty,
    cells: ArrayList(Cell) = .empty,
    rows: ArrayList(Row) = .empty,
    cell: ArrayList(u8) = .empty,
    in_thead: bool = false,
    in_cell: bool = false,
    last_was_newline: bool = true,
    blank_emitted: bool = false,

    //
    // Frees everything.
    //
    pub fn deinit(self: *AnsiRenderer, gpa: Allocator) void {
        self.out.deinit(gpa);
        self.containers.deinit(gpa);
        if (self.link) |link| {
            gpa.free(link.href);
        }
        self.image_alt.deinit(gpa);
        self.code.deinit(gpa);
        self.heading.deinit(gpa);
        self.free_table(gpa);
        self.cells.deinit(gpa);
        self.rows.deinit(gpa);
        self.cell.deinit(gpa);
    }

    //
    // Frees the rows and cells gathered so far.
    //
    pub fn free_table(self: *AnsiRenderer, gpa: Allocator) void {
        for (self.cells.items) |cell| {
            gpa.free(cell.content);
        }
        self.cells.clearRetainingCapacity();
        for (self.rows.items) |row| {
            for (row.cells) |cell| {
                gpa.free(cell.content);
            }
            gpa.free(row.cells);
        }
        self.rows.clearRetainingCapacity();
    }

    //
    // Opens a block.
    //
    pub fn enter_block(self: *AnsiRenderer, gpa: Allocator, block: core.Block) Error!void {
        switch (block.kind) {
            .doc => {},
            .quote => {
                try self.ensure_blank_line(gpa);
                try self.push_container(gpa, .{ .kind = .quote, .indent = 2 });
            },
            .ul => {
                try self.ensure_newline(gpa);
                try self.push_container(gpa, .{ .kind = .ul, .indent = 2 });
            },
            .ol => {
                try self.ensure_newline(gpa);
                try self.push_container(gpa, .{ .kind = .ol, .data = block.data, .indent = 3 });
            },
            .li => try self.enter_item(gpa, block.data),
            .hr => try self.write_rule(gpa),
            .h => {
                try self.ensure_blank_line(gpa);
                self.heading_level = block.data;
                self.heading.clearRetainingCapacity();
            },
            .code => {
                try self.ensure_blank_line(gpa);
                self.in_code_block = true;
                self.code.clearRetainingCapacity();
            },
            .html => try self.ensure_newline(gpa),
            .p => {
                const top = self.containers.getLastOrNull();
                if (top == null or top.?.kind != .li or self.column == 0) {
                    try self.ensure_blank_line(gpa);
                    try self.write_indent(gpa);
                }
            },
            .table => {
                try self.ensure_blank_line(gpa);
                self.in_thead = false;
                self.free_table(gpa);
            },
            .thead => self.in_thead = true,
            .tbody => self.in_thead = false,
            .tr => {},
            .th, .td => {
                self.in_cell = true;
                self.cell.clearRetainingCapacity();
            },
        }
    }

    //
    // Opens a list's item, writing its bullet, number or box.
    //
    pub fn enter_item(self: *AnsiRenderer, gpa: Allocator, mark: u32) Error!void {
        try self.ensure_newline(gpa);
        try self.write_indent(gpa);
        var item: Container = .{ .kind = .li, .indent = 0 };
        const list = self.parent_list();
        if (list) |found| {
            item.index = found.index;
            found.index += 1;
        }
        var bytes: [16]u8 = undefined;
        var glyph: []const u8 = "* ";
        var color: []const u8 = cyan;
        if (mark != 0) {
            const checked = core.is_task_checked(mark);
            color = dim;
            if (checked) {
                color = green;
            }
            glyph = task_glyph(checked, self.theme.colors);
        } else if (list != null and list.?.kind == .ol) {
            const number = list.?.data +% item.index;
            glyph = std.fmt.bufPrint(&bytes, "{d}. ", .{number}) catch unreachable;
        } else if (self.theme.colors) {
            glyph = "• ";
        }
        try self.write_styled(gpa, color, glyph);
        try self.write_styled(gpa, reset, "");
        item.indent = @intCast(visible_width(glyph));
        try self.push_container(gpa, item);
    }

    //
    // Writes a thematic break.
    //
    pub fn write_rule(self: *AnsiRenderer, gpa: Allocator) Error!void {
        try self.ensure_blank_line(gpa);
        try self.write_indent(gpa);
        var width: u32 = 60;
        if (self.theme.columns > 0) {
            width = @min(self.theme.columns, 60);
        }
        width -|= self.current_indent();
        try self.write_styled(gpa, dim, "");
        for (0..width) |_| {
            try self.write_raw(gpa, self.box().horizontal);
        }
        try self.write_styled(gpa, reset, "");
        try self.write_raw(gpa, "\n");
        self.last_was_newline = true;
        self.column = 0;
    }

    //
    // Closes a block.
    //
    pub fn leave_block(self: *AnsiRenderer, gpa: Allocator, block: core.Block) Error!void {
        switch (block.kind) {
            .doc, .hr, .thead, .tbody => {},
            .quote, .ul, .ol, .li => {
                self.pop_container();
                try self.ensure_newline(gpa);
            },
            .h => {
                try self.flush_heading(gpa);
                self.heading_level = 0;
            },
            .code => {
                try self.flush_code(gpa, core.text_of(block.language));
                self.in_code_block = false;
            },
            .html => try self.ensure_newline(gpa),
            .p => {
                try self.write_styled(gpa, reset, "");
                try self.ensure_newline(gpa);
                self.column = 0;
            },
            .table => {
                try self.flush_table(gpa);
                try self.ensure_newline(gpa);
            },
            .tr => {
                const cells = try self.cells.toOwnedSlice(gpa);
                errdefer {
                    for (cells) |cell| {
                        gpa.free(cell.content);
                    }
                    gpa.free(cells);
                }
                try self.rows.append(gpa, .{ .cells = cells, .is_header = self.in_thead });
            },
            .th, .td => {
                self.in_cell = false;
                const content = try gpa.dupe(u8, self.cell.items);
                errdefer gpa.free(content);
                try self.cells.append(gpa, .{ .content = content, .alignment = block.data });
            },
        }
    }

    //
    // Opens a span.
    //
    pub fn enter_span(self: *AnsiRenderer, gpa: Allocator, span: core.Span) Error!void {
        switch (span.kind) {
            .em => {
                self.styles.em = true;
                try self.write_styled(gpa, italic, "");
            },
            .strong => {
                self.styles.strong = true;
                try self.write_styled(gpa, bold, "");
            },
            .u => {
                self.styles.u = true;
                try self.write_styled(gpa, underline, "");
            },
            .del => {
                self.styles.del = true;
                try self.write_styled(gpa, strikethrough, "");
            },
            .code => {
                self.styles.code = true;
                try self.write_styled(gpa, code_span_open(self.theme.light), "");
            },
            .a => try self.enter_link(gpa, span),
            .img => {
                self.image_depth += 1;
                if (self.image_depth == 1) {
                    self.image_alt.clearRetainingCapacity();
                }
            },
            .wikilink => try self.write_styled(gpa, blue, "[["),
            .latexmath => try self.write_styled(gpa, magenta, "$"),
            .latexmath_display => try self.write_styled(gpa, magenta, "$$"),
        }
    }

    //
    // Opens a link.
    //
    pub fn enter_link(self: *AnsiRenderer, gpa: Allocator, span: core.Span) Error!void {
        if (self.link) |*link| {
            link.depth += 1;
            return;
        }
        const href = try sanitized(gpa, core.text_of(span.href));
        self.link = .{ .depth = 1, .href = href };
        if (self.theme.hyperlinks) {
            try self.write_escape(gpa, "\x1b]8;;");
            try self.write_escape(gpa, href);
            try self.write_escape(gpa, "\x1b\\");
        }
        try self.write_styled(gpa, blue, "");
        try self.write_styled(gpa, underline, "");
    }

    //
    // Closes a span.
    //
    pub fn leave_span(self: *AnsiRenderer, gpa: Allocator, span: core.Span) Error!void {
        switch (span.kind) {
            .em => {
                self.styles.em = false;
                try self.end_style(gpa, "\x1b[23m");
            },
            .strong => {
                self.styles.strong = false;
                try self.end_style(gpa, "\x1b[22m");
            },
            .u => {
                self.styles.u = false;
                try self.end_style(gpa, "\x1b[24m");
            },
            .del => {
                self.styles.del = false;
                try self.end_style(gpa, "\x1b[29m");
            },
            .code => {
                self.styles.code = false;
                try self.write_styled(gpa, "\x1b[39m\x1b[49m", "");
                try self.reapply_styles(gpa);
            },
            .a => try self.leave_link(gpa),
            .img => {
                if (self.image_depth == 1) {
                    try self.write_image(gpa, span);
                    self.image_alt.clearRetainingCapacity();
                }
                self.image_depth -|= 1;
            },
            .wikilink => try self.end_marked(gpa, "]]"),
            .latexmath => try self.end_marked(gpa, "$"),
            .latexmath_display => try self.end_marked(gpa, "$$"),
        }
    }

    //
    // Ends a style, and in a heading writes the heading's own again, which that may end too.
    //
    pub fn end_style(self: *AnsiRenderer, gpa: Allocator, off: []const u8) Error!void {
        try self.write_styled(gpa, off, "");
        if (self.heading_level > 0) {
            try self.reapply_styles(gpa);
        }
    }

    //
    // Writes what closes a wiki link or an equation, on the line of what it closes.
    //
    pub fn end_marked(self: *AnsiRenderer, gpa: Allocator, mark: []const u8) Error!void {
        try self.emit_inline(gpa, mark);
        if (self.in_main_flow()) {
            self.advance(mark);
        }
        try self.write_styled(gpa, "\x1b[39m", "");
        try self.reapply_styles(gpa);
    }

    //
    // Closes a link, writing its address after it when the terminal can't open links.
    //
    pub fn leave_link(self: *AnsiRenderer, gpa: Allocator) Error!void {
        if (self.link == null) {
            return;
        }
        if (self.link.?.depth > 1) {
            self.link.?.depth -= 1;
            return;
        }
        const href = self.link.?.href;
        self.link = null;
        defer gpa.free(href);
        try self.write_styled(gpa, "\x1b[24m\x1b[39m", "");
        try self.reapply_styles(gpa);
        if (self.theme.colors and self.theme.hyperlinks) {
            try self.write_escape(gpa, link_end);
        } else if (href.len > 0 and self.image_depth == 0) {
            try self.write_styled(gpa, dim, " (");
            try self.write_styled(gpa, "", href);
            try self.write_styled(gpa, dim, ")");
            try self.write_styled(gpa, "\x1b[39m\x1b[22m", "");
            try self.reapply_styles(gpa);
        }
    }

    //
    // Writes a text.
    //
    pub fn text(
        self: *AnsiRenderer,
        gpa: Allocator,
        kind: core.TextType,
        given: []const u8,
    ) Error!void {
        const content = try sanitized(gpa, given);
        defer gpa.free(content);
        switch (kind) {
            .null_char => try self.write_content(gpa, "\xef\xbf\xbd"),
            .br => try self.write_content(gpa, "\n"),
            .softbr => try self.write_content(gpa, " "),
            .html => {
                try self.write_styled(gpa, dim, "");
                try self.write_content(gpa, content);
                try self.write_styled(gpa, "\x1b[22m", "");
                try self.reapply_styles(gpa);
            },
            .entity => {
                var bytes: [8]u8 = undefined;
                const decoded = core.decode_entity(content, &bytes) orelse content;
                const clean = try sanitized(gpa, decoded);
                defer gpa.free(clean);
                try self.write_content(gpa, clean);
            },
            .code, .latexmath => {
                if (self.in_code_block and self.image_depth == 0) {
                    try self.code.appendSlice(gpa, content);
                } else {
                    try self.write_styled(gpa, "", content);
                }
            },
            .normal => try self.write_content(gpa, content),
        }
    }

    //
    // Whether text goes straight to the output, not to a buffer of a cell, a heading, a code
    // block or an image.
    //
    pub fn in_main_flow(self: *const AnsiRenderer) bool {
        return !self.in_cell and self.heading_level == 0 and !self.in_code_block and
            self.image_depth == 0;
    }

    //
    // Moves the column past `content`, which was written.
    //
    pub fn advance(self: *AnsiRenderer, content: []const u8) void {
        self.column += @intCast(visible_width(content));
        self.last_was_newline = false;
    }

    //
    // Writes text to the buffer that is open, or wrapped to the output.
    //
    pub fn write_content(self: *AnsiRenderer, gpa: Allocator, data: []const u8) Error!void {
        if (self.image_depth > 0) {
            try self.image_alt.appendSlice(gpa, data);
        } else if (self.in_code_block) {
            try self.code.appendSlice(gpa, data);
        } else if (self.heading_level > 0) {
            try self.heading.appendSlice(gpa, data);
        } else if (self.in_cell) {
            try self.cell.appendSlice(gpa, data);
        } else {
            try self.write_wrapped(gpa, data);
        }
    }

    //
    // Writes text whose lines may be as long as they are.
    //
    pub fn write_unwrapped(self: *AnsiRenderer, gpa: Allocator, data: []const u8) Error!void {
        var start: usize = 0;
        for (data, 0..) |byte, index| {
            if (byte == '\n') {
                try self.write_raw(gpa, data[start .. index + 1]);
                self.column = 0;
                self.last_was_newline = true;
                try self.write_indent(gpa);
                start = index + 1;
            }
        }
        if (start < data.len) {
            try self.write_raw(gpa, data[start..]);
            self.advance(data[start..]);
        }
    }

    //
    // Ends the line and indents the next.
    //
    pub fn next_line(self: *AnsiRenderer, gpa: Allocator) Error!void {
        try self.write_raw(gpa, "\n");
        self.last_was_newline = true;
        self.column = 0;
        try self.write_indent(gpa);
    }

    //
    // Writes text, breaking a line at a space when the next word would pass the last column
    // (write_wrapped).
    //
    pub fn write_wrapped(self: *AnsiRenderer, gpa: Allocator, data: []const u8) Error!void {
        if (self.theme.columns == 0) {
            return self.write_unwrapped(gpa, data);
        }
        const indent = self.current_indent();
        const max: u32 = self.theme.columns;
        const room = max -| indent;
        var index: usize = 0;
        while (index < data.len) {
            if (data[index] == '\n') {
                index += 1;
                try self.next_line(gpa);
                continue;
            }
            if (data[index] == ' ' and self.column >= max) {
                index = skip_spaces(data, index);
                try self.next_line(gpa);
                continue;
            }
            const end = word_end(data, index);
            const word = data[index..end];
            const width = visible_width(word);
            if (room > 0 and width > room) {
                try self.write_long_word(gpa, word);
            } else {
                if (self.column > indent and self.column + width > max) {
                    try self.break_before(gpa, width);
                }
                try self.write_raw(gpa, word);
                self.column += @intCast(width);
                self.last_was_newline = word.len == 0;
            }
            index = end;
            if (index < data.len and data[index] == ' ') {
                const next = skip_spaces(data, index);
                const next_width = visible_width(data[next..word_end(data, next)]);
                const passes = self.column + 1 + next_width > max;
                if (self.column > indent and passes and next_width <= room) {
                    try self.next_line(gpa);
                } else {
                    self.soft_break = .{
                        .at = self.out.items.len,
                        .column = self.column + 1,
                        .styles = self.styles,
                        .in_link = self.link != null,
                    };
                    try self.write_raw(gpa, " ");
                    self.column += 1;
                }
                index = next;
            }
        }
    }

    //
    // Writes a word that is wider than a line, filling each line.
    //
    pub fn write_long_word(self: *AnsiRenderer, gpa: Allocator, word: []const u8) Error!void {
        var rest = word;
        while (rest.len > 0) {
            const room = self.theme.columns -| self.column;
            if (room == 0) {
                try self.wrap_break(gpa);
                if (self.column >= self.theme.columns) {
                    return self.write_raw(gpa, rest);
                }
                continue;
            }
            var cut = visible_index_at(rest, room);
            if (cut == 0) {
                cut = @min(rest.len, text_width.sequence_length(rest[0]));
            }
            try self.write_raw(gpa, rest[0..cut]);
            self.advance(rest[0..cut]);
            rest = rest[cut..];
            if (rest.len > 0) {
                try self.wrap_break(gpa);
            }
        }
    }

    //
    // Writes bytes to the buffer that is open, or the output. An image's text takes no escape
    // sequences.
    //
    pub fn emit_inline(self: *AnsiRenderer, gpa: Allocator, bytes: []const u8) Error!void {
        if (self.image_depth > 0) {
            var index: usize = 0;
            while (index < bytes.len) {
                if (bytes[index] == 0x1b) {
                    index = skip_escape(bytes, index);
                    continue;
                }
                const end = std.mem.findScalarPos(u8, bytes, index, 0x1b) orelse bytes.len;
                try self.image_alt.appendSlice(gpa, bytes[index..end]);
                index = end;
            }
        } else if (self.in_cell) {
            try self.cell.appendSlice(gpa, bytes);
        } else if (self.heading_level > 0) {
            try self.heading.appendSlice(gpa, bytes);
        } else {
            try self.out.appendSlice(gpa, bytes);
        }
    }

    //
    // Writes a style's escape sequence, with colors, and then text that is broken only where it
    // is wider than a line (write_styled).
    //
    pub fn write_styled(
        self: *AnsiRenderer,
        gpa: Allocator,
        prefix: []const u8,
        content: []const u8,
    ) Error!void {
        const main_flow = self.in_main_flow();
        const max: u32 = self.theme.columns;
        if (main_flow and max > 0 and content.len > 0) {
            const width = visible_width(content);
            if (width > 0 and self.column > self.current_indent() and self.column + width > max) {
                try self.break_before(gpa, width);
            }
        }
        if (self.theme.colors) {
            try self.emit_inline(gpa, prefix);
        }
        if (content.len == 0) {
            return;
        }
        if (!main_flow) {
            return self.emit_inline(gpa, content);
        }
        if (max == 0) {
            return self.emit_piece(gpa, content);
        }
        var rest = content;
        while (rest.len > 0) {
            const room = max -| self.column;
            const fresh = self.column <= self.current_indent();
            if (room == 0) {
                if (fresh) {
                    return self.emit_piece(gpa, rest);
                }
                try self.wrap_break(gpa);
                continue;
            }
            var cut = visible_index_at(rest, room);
            if (cut == rest.len) {
                return self.emit_piece(gpa, rest);
            }
            if (cut == 0) {
                if (!fresh) {
                    try self.wrap_break(gpa);
                    continue;
                }
                cut = visible_index_at(rest, 2);
                if (cut == 0) {
                    cut = @min(rest.len, text_width.sequence_length(rest[0]));
                }
            }
            try self.emit_piece(gpa, rest[0..cut]);
            rest = rest[cut..];
            if (rest.len > 0) {
                try self.wrap_break(gpa);
            }
        }
    }

    //
    // Writes a piece of text to the line.
    //
    pub fn emit_piece(self: *AnsiRenderer, gpa: Allocator, piece: []const u8) Error!void {
        try self.emit_inline(gpa, piece);
        self.advance(piece);
    }

    //
    // Breaks the line before a word of `width` columns that doesn't fit, at the line's last
    // space, so that what was written after it moves down with the word (break_before).
    //
    pub fn break_before(self: *AnsiRenderer, gpa: Allocator, width: usize) Error!void {
        const room = self.theme.columns -| self.current_indent();
        const space = self.soft_break orelse return self.wrap_break(gpa);
        self.soft_break = null;
        if (space.at >= self.out.items.len or self.column < space.column) {
            return self.wrap_break(gpa);
        }
        const since = self.out.items[space.at..];
        const moved = self.column - space.column;
        const fits = moved == 0 or moved + width <= room;
        if (since[0] != ' ' or std.mem.findScalar(u8, since, '\n') != null or !fits) {
            return self.wrap_break(gpa);
        }
        const moved_bytes = since.len - 1;
        _ = self.out.orderedRemove(space.at);
        const styles = self.styles;
        const link = self.link;
        self.styles = space.styles;
        self.link = null;
        if (space.in_link) {
            self.link = .{ .depth = 1, .href = &.{} };
        }
        const broken = self.wrap_break(gpa);
        self.styles = styles;
        self.link = link;
        try broken;
        std.mem.rotate(u8, self.out.items[space.at..], moved_bytes);
        self.column += moved;
        self.last_was_newline = moved == 0;
    }

    //
    // Ends the line inside a span, with its colors off for the line's end and the indentation
    // (wrap_break).
    //
    pub fn wrap_break(self: *AnsiRenderer, gpa: Allocator) Error!void {
        const has_style = self.styles.any() or self.link != null;
        if (self.theme.colors and has_style) {
            try self.out.appendSlice(gpa, "\x1b[39m\x1b[49m");
        }
        try self.out.append(gpa, '\n');
        self.last_was_newline = true;
        self.column = 0;
        try self.write_indent(gpa);
        if (has_style) {
            try self.reapply_styles(gpa);
        }
    }

    //
    // Writes bytes as they are, without moving the column.
    //
    pub fn write_raw(self: *AnsiRenderer, gpa: Allocator, data: []const u8) Error!void {
        if (data.len == 0) {
            return;
        }
        try self.emit_inline(gpa, data);
        self.last_was_newline = data[data.len - 1] == '\n';
    }

    //
    // Writes an escape sequence, with colors and never into an image's text
    // (write_raw_no_color).
    //
    pub fn write_escape(self: *AnsiRenderer, gpa: Allocator, data: []const u8) Error!void {
        if (self.theme.colors and self.image_depth == 0) {
            try self.emit_inline(gpa, data);
        }
    }

    //
    // Writes the escape sequences of every open style (reapply_styles).
    //
    pub fn reapply_styles(self: *AnsiRenderer, gpa: Allocator) Error!void {
        if (!self.theme.colors) {
            return;
        }
        if (self.heading_level > 0) {
            try self.emit_inline(gpa, bold);
            try self.emit_inline(gpa, heading_color(self.heading_level));
        }
        if (self.styles.strong) {
            try self.emit_inline(gpa, bold);
        }
        if (self.styles.em) {
            try self.emit_inline(gpa, italic);
        }
        if (self.styles.u) {
            try self.emit_inline(gpa, underline);
        }
        if (self.styles.del) {
            try self.emit_inline(gpa, strikethrough);
        }
        if (self.styles.code) {
            try self.emit_inline(gpa, code_span_open(self.theme.light));
        }
        if (self.link != null) {
            try self.emit_inline(gpa, blue);
            try self.emit_inline(gpa, underline);
        }
    }

    //
    // Opens a quote, list or item.
    //
    pub fn push_container(self: *AnsiRenderer, gpa: Allocator, entry: Container) Error!void {
        try self.containers.append(gpa, entry);
        if (entry.kind == .quote) {
            self.quote_depth += 1;
        } else {
            self.list_indent += entry.indent;
        }
    }

    //
    // Closes the innermost quote, list or item.
    //
    pub fn pop_container(self: *AnsiRenderer) void {
        const entry = self.containers.pop() orelse return;
        if (entry.kind == .quote) {
            self.quote_depth -= 1;
        } else {
            self.list_indent -= entry.indent;
        }
    }

    //
    // The quote bars a line starts with, two columns each.
    //
    pub fn quote_bars(self: *const AnsiRenderer) u32 {
        return @min(self.quote_depth, max_indent / 2);
    }

    //
    // The columns a line is indented by.
    //
    pub fn current_indent(self: *const AnsiRenderer) u32 {
        const bars = self.quote_bars() * 2;
        return bars + @min(self.list_indent, max_indent - bars);
    }

    //
    // Starts a line with the quotes' bars and the lists' indentation (write_indent).
    //
    pub fn write_indent(self: *AnsiRenderer, gpa: Allocator) Error!void {
        self.blank_emitted = false;
        const bars = self.quote_bars();
        const spaces = self.current_indent() - bars * 2;
        if (self.theme.colors and bars > 0) {
            try self.out.appendSlice(gpa, "\x1b[38;5;242m");
        }
        for (0..bars) |_| {
            try self.out.appendSlice(gpa, self.box().vertical);
            try self.out.append(gpa, ' ');
        }
        if (self.theme.colors and bars > 0) {
            try self.out.appendSlice(gpa, "\x1b[39m");
            try self.reapply_styles(gpa);
        }
        try self.out.appendNTimes(gpa, ' ', spaces);
        self.column += bars * 2 + spaces;
    }

    //
    // Ends the line when something stands on it.
    //
    pub fn ensure_newline(self: *AnsiRenderer, gpa: Allocator) Error!void {
        if (!self.last_was_newline) {
            try self.out.append(gpa, '\n');
            self.column = 0;
            self.last_was_newline = true;
        }
    }

    //
    // Leaves one empty line, with the quotes' bars, after what was written (ensure_blank_line).
    //
    pub fn ensure_blank_line(self: *AnsiRenderer, gpa: Allocator) Error!void {
        try self.ensure_newline(gpa);
        const items = self.out.items;
        if (self.blank_emitted or items.len == 0) {
            return;
        }
        const ends_line = items[items.len - 1] == '\n';
        if (ends_line and (items.len == 1 or items[items.len - 2] == '\n')) {
            return;
        }
        const bars = self.quote_bars();
        if (bars > 0) {
            if (self.theme.colors) {
                try self.out.appendSlice(gpa, "\x1b[38;5;242m");
            }
            for (0..bars) |_| {
                try self.out.appendSlice(gpa, self.box().vertical);
            }
            if (self.theme.colors) {
                try self.out.appendSlice(gpa, "\x1b[39m");
            }
        }
        try self.out.append(gpa, '\n');
        self.column = 0;
        self.blank_emitted = true;
    }

    //
    // The innermost open list.
    //
    pub fn parent_list(self: *AnsiRenderer) ?*Container {
        var index = self.containers.items.len;
        while (index > 0) {
            index -= 1;
            const entry = &self.containers.items[index];
            if (entry.kind == .ul or entry.kind == .ol) {
                return entry;
            }
        }
        return null;
    }

    //
    // What boxes are drawn with.
    //
    pub fn box(self: *const AnsiRenderer) *const Box {
        if (self.theme.colors) {
            return &drawn_box;
        }
        return &plain_box;
    }

    //
    // Writes an escape sequence to the output, with colors.
    //
    pub fn write_color(self: *AnsiRenderer, gpa: Allocator, sequence: []const u8) Error!void {
        if (self.theme.colors) {
            try self.out.appendSlice(gpa, sequence);
        }
    }

    //
    // Ends a line of a box: colors off, and the next line starts.
    //
    pub fn end_line(self: *AnsiRenderer, gpa: Allocator) Error!void {
        try self.write_color(gpa, reset);
        try self.out.append(gpa, '\n');
        self.last_was_newline = true;
    }

    //
    // Writes the heading gathered, with a line under one of the first two levels (flush_heading).
    //
    pub fn flush_heading(self: *AnsiRenderer, gpa: Allocator) Error!void {
        const level = self.heading_level;
        self.heading_level = 0;
        const content = self.heading.items;
        try self.write_indent(gpa);
        try self.write_color(gpa, bold);
        try self.write_color(gpa, heading_color(level));
        try self.out.appendSlice(gpa, content);
        try self.end_line(gpa);
        self.column = 0;
        if (level > 2) {
            return;
        }
        try self.write_indent(gpa);
        var width = @max(visible_width(content), 3);
        if (self.theme.columns > 0) {
            width = @min(width, self.theme.columns -| self.current_indent());
        }
        try self.write_color(gpa, dim);
        var line: []const u8 = "-";
        if (self.theme.colors) {
            line = "─";
        }
        if (level == 1) {
            line = "=";
            if (self.theme.colors) {
                line = "═";
            }
        }
        for (0..width) |_| {
            try self.out.appendSlice(gpa, line);
        }
        try self.end_line(gpa);
        self.column = 0;
    }

    //
    // Writes the code block gathered in a box, its language on top, with JavaScript and
    // TypeScript in color (flush_code_block).
    //
    pub fn flush_code(self: *AnsiRenderer, gpa: Allocator, language: []const u8) Error!void {
        var body: []const u8 = self.code.items;
        if (std.mem.endsWith(u8, body, "\n")) {
            body = body[0 .. body.len - 1];
        }
        const badge = try sanitized(gpa, language);
        defer gpa.free(badge);
        const edges = self.box();
        try self.write_color(gpa, dim);
        try self.write_indent(gpa);
        if (badge.len == 0) {
            try self.write_color(gpa, dim);
        }
        try self.out.appendSlice(gpa, edges.top_left);
        try self.out.appendSlice(gpa, edges.horizontal);
        if (badge.len > 0) {
            try self.out.append(gpa, ' ');
            try self.write_color(gpa, reset ++ dim ++ italic);
            try self.out.appendSlice(gpa, badge);
        }
        try self.end_line(gpa);
        const colored = self.theme.colors and highlight.is_javascript(language);
        var lines = std.mem.splitScalar(u8, body, '\n');
        while (lines.next()) |line| {
            try self.write_indent(gpa);
            try self.write_color(gpa, dim);
            try self.out.appendSlice(gpa, edges.vertical);
            try self.out.append(gpa, ' ');
            try self.write_color(gpa, reset);
            if (colored) {
                try highlight.write_highlighted(gpa, &self.out, line);
            } else {
                try self.out.appendSlice(gpa, line);
            }
            try self.out.append(gpa, '\n');
        }
        try self.write_indent(gpa);
        try self.write_color(gpa, dim);
        try self.out.appendSlice(gpa, edges.bottom_left);
        try self.out.appendSlice(gpa, edges.horizontal);
        try self.end_line(gpa);
        self.column = 0;
    }

    //
    // Writes the table gathered, its columns as wide as their widest cell, the widest made
    // narrower until the table fits the terminal (flush_table).
    //
    pub fn flush_table(self: *AnsiRenderer, gpa: Allocator) Error!void {
        var count: usize = 0;
        for (self.rows.items) |row| {
            count = @max(count, row.cells.len);
        }
        if (count == 0) {
            return;
        }
        const widths = try gpa.alloc(usize, count);
        defer gpa.free(widths);
        @memset(widths, 3);
        const alignments = try gpa.alloc(u32, count);
        defer gpa.free(alignments);
        @memset(alignments, 0);
        for (self.rows.items) |row| {
            for (row.cells, 0..) |cell, index| {
                widths[index] = @max(widths[index], visible_width(cell.content));
                if (alignments[index] == 0) {
                    alignments[index] = cell.alignment;
                }
            }
        }
        if (self.theme.columns > 0) {
            fit_widths(widths, self.current_indent(), self.theme.columns);
        }
        const edges = self.box();
        try self.write_border(gpa, widths, edges.top_left, edges.top, edges.top_right);
        var separated = false;
        for (self.rows.items) |row| {
            try self.write_row(gpa, row, widths, alignments);
            if (row.is_header and !separated) {
                try self.write_border(gpa, widths, edges.left, edges.cross, edges.right);
                separated = true;
            }
        }
        try self.write_border(gpa, widths, edges.bottom_left, edges.bottom, edges.bottom_right);
        self.column = 0;
        self.free_table(gpa);
    }

    //
    // Writes a horizontal line of a table's box.
    //
    pub fn write_border(
        self: *AnsiRenderer,
        gpa: Allocator,
        widths: []const usize,
        first: []const u8,
        between: []const u8,
        last: []const u8,
    ) Error!void {
        try self.write_indent(gpa);
        try self.write_color(gpa, dim);
        try self.out.appendSlice(gpa, first);
        for (widths, 0..) |width, index| {
            for (0..width + 2) |_| {
                try self.out.appendSlice(gpa, self.box().horizontal);
            }
            if (index == widths.len - 1) {
                try self.out.appendSlice(gpa, last);
            } else {
                try self.out.appendSlice(gpa, between);
            }
        }
        try self.end_line(gpa);
    }

    //
    // Writes a table's row, each cell wrapped inside its column (write_row_cells).
    //
    pub fn write_row(
        self: *AnsiRenderer,
        gpa: Allocator,
        row: Row,
        widths: []const usize,
        alignments: []const u32,
    ) Error!void {
        var segments: ArrayList(Segment) = .empty;
        defer segments.deinit(gpa);
        const starts = try gpa.alloc(usize, widths.len + 1);
        defer gpa.free(starts);
        var lines: usize = 1;
        for (widths, 0..) |width, index| {
            starts[index] = segments.items.len;
            if (index < row.cells.len) {
                try split_cell(gpa, &segments, row.cells[index].content, width);
            }
            lines = @max(lines, segments.items.len - starts[index]);
        }
        starts[widths.len] = segments.items.len;
        for (0..lines) |line| {
            try self.write_indent(gpa);
            try self.write_bar(gpa);
            for (widths, 0..) |width, index| {
                var segment: Segment = .{ .content = "", .state = .{} };
                if (line < starts[index + 1] - starts[index]) {
                    segment = segments.items[starts[index] + line];
                }
                var alignment = alignments[index];
                if (index < row.cells.len and row.cells[index].alignment != 0) {
                    alignment = row.cells[index].alignment;
                }
                try self.out.append(gpa, ' ');
                if (row.is_header) {
                    try self.write_color(gpa, bold);
                }
                if (self.theme.colors and line > 0) {
                    try segment.state.write_opens(gpa, &self.out);
                }
                const padding = width -| visible_width(segment.content);
                const left = switch (alignment) {
                    2 => padding / 2,
                    3 => padding,
                    else => 0,
                };
                try self.out.appendNTimes(gpa, ' ', left);
                try self.out.appendSlice(gpa, segment.content);
                if (self.theme.colors) {
                    var state = segment.state;
                    state.scan(segment.content);
                    try state.write_closes(gpa, &self.out);
                }
                if (row.is_header) {
                    try self.write_color(gpa, reset);
                }
                try self.out.appendNTimes(gpa, ' ', padding - left + 1);
                try self.write_bar(gpa);
            }
            try self.out.append(gpa, '\n');
        }
        self.last_was_newline = true;
    }

    //
    // Writes a vertical line of a table's box.
    //
    pub fn write_bar(self: *AnsiRenderer, gpa: Allocator) Error!void {
        try self.write_color(gpa, dim);
        try self.out.appendSlice(gpa, self.box().vertical);
        try self.write_color(gpa, reset);
    }

    //
    // Writes an image: a PNG in the address itself for a terminal with Kitty's graphics, else its
    // text, its title or "(image)", as a link to it (emit_image).
    //
    pub fn write_image(self: *AnsiRenderer, gpa: Allocator, span: core.Span) Error!void {
        const source = try sanitized(gpa, core.text_of(span.href));
        defer gpa.free(source);
        const title = try sanitized(gpa, core.text_of(span.title));
        defer gpa.free(title);
        const alt = try gpa.dupe(u8, self.image_alt.items);
        defer gpa.free(alt);
        const depth = self.image_depth;
        self.image_depth = 0;
        defer self.image_depth = depth;
        const graphics = self.theme.colors and self.theme.kitty_graphics;
        if (graphics and !self.in_cell and self.heading_level == 0) {
            if (png_payload(source)) |payload| {
                try self.write_escape(gpa, "\x1b_Ga=T,t=d,f=100,q=2;");
                try self.write_escape(gpa, payload);
                try self.write_escape(gpa, "\x1b\\");
                return self.next_line(gpa);
            }
        }
        const linked = self.theme.colors and self.theme.hyperlinks and source.len > 0 and
            self.link == null and !std.mem.startsWith(u8, source, "data:");
        if (linked) {
            try self.write_escape(gpa, "\x1b]8;;");
            try self.write_escape(gpa, source);
            try self.write_escape(gpa, "\x1b\\");
        }
        var marker: []const u8 = "[img] ";
        if (self.theme.colors) {
            marker = "📷 ";
        }
        try self.write_styled(gpa, magenta, marker);
        if (alt.len > 0) {
            try self.write_content(gpa, alt);
        } else if (title.len > 0) {
            try self.write_content(gpa, title);
        } else {
            try self.write_content(gpa, "(image)");
        }
        try self.write_styled(gpa, reset, "");
        try self.reapply_styles(gpa);
        if (linked) {
            try self.write_escape(gpa, link_end);
        }
    }
};

//
// What stands before a task's text.
//
pub fn task_glyph(checked: bool, colors: bool) []const u8 {
    if (colors) {
        if (checked) {
            return "☒ ";
        }
        return "☐ ";
    }
    if (checked) {
        return "[x] ";
    }
    return "[ ] ";
}

//
// The index after the spaces at `start`.
//
pub fn skip_spaces(data: []const u8, start: usize) usize {
    return std.mem.findNonePos(u8, data, start, " ") orelse data.len;
}

//
// The index after the word at `start`.
//
pub fn word_end(data: []const u8, start: usize) usize {
    return std.mem.findAnyPos(u8, data, start, " \n") orelse data.len;
}

//
// Makes the widest column narrower, one at a time, until a table of these widths fits `columns`
// or every column is 3 wide.
//
pub fn fit_widths(widths: []usize, indent: u32, columns: u32) void {
    var total: usize = indent + 1;
    for (widths) |width| {
        total += width + 3;
    }
    while (total > columns) : (total -= 1) {
        var widest: usize = 0;
        for (widths, 0..) |width, index| {
            if (width > widths[widest]) {
                widest = index;
            }
        }
        if (widths[widest] <= 3) {
            return;
        }
        widths[widest] -= 1;
    }
}

//
// A line of a cell, and the escape sequences that are in force where it starts.
//
pub const Segment = struct { content: []const u8, state: CellState };

//
// Adds the lines of a cell's content in a column of `width`.
//
pub fn split_cell(
    gpa: Allocator,
    segments: *ArrayList(Segment),
    content: []const u8,
    width: usize,
) Error!void {
    var rest = content;
    var state: CellState = .{};
    while (rest.len > 0) {
        var cut = visible_index_at(rest, width);
        if (cut < rest.len) {
            const space = last_space(rest[0..cut]);
            if (space > 0) {
                cut = space;
            }
        }
        if (cut == 0) {
            cut = @min(rest.len, text_width.sequence_length(rest[0]));
        }
        try segments.append(gpa, .{ .content = rest[0..cut], .state = state });
        state.scan(rest[0..cut]);
        rest = rest[skip_spaces(rest, cut)..];
    }
}

//
// The place of the last space outside an escape sequence, or 0 when there is none after the
// first byte (last_word_break_outside_escapes).
//
pub fn last_space(bytes: []const u8) usize {
    var last: usize = 0;
    var index: usize = 0;
    while (index < bytes.len) {
        if (bytes[index] == 0x1b) {
            index = skip_escape(bytes, index);
            continue;
        }
        if (bytes[index] == ' ') {
            last = index;
        }
        index += 1;
    }
    return last;
}

//
// The index after the escape sequence at `start`: a CSI sequence to its final byte, an OSC one to
// its terminator, another to the byte after ESC.
//
pub fn skip_escape(bytes: []const u8, start: usize) usize {
    var index = start + 1;
    if (index == bytes.len) {
        return index;
    }
    const kind = bytes[index];
    index += 1;
    if (kind == '[') {
        while (index < bytes.len) : (index += 1) {
            if (bytes[index] >= 0x40 and bytes[index] <= 0x7e) {
                return index + 1;
            }
        }
    } else if (kind == ']') {
        while (index < bytes.len) : (index += 1) {
            if (bytes[index] == 0x07) {
                return index + 1;
            }
            if (std.mem.startsWith(u8, bytes[index..], "\x1b\\")) {
                return index + 2;
            }
        }
    }
    return index;
}

//
// The styles and the link that are in force at a place in a cell (CellAnsiState). `foreground`,
// `background` and `link` are the sequences that set them.
//
pub const CellState = struct {
    bold: bool = false,
    italic: bool = false,
    underline: bool = false,
    strike: bool = false,
    dim: bool = false,
    foreground: []const u8 = "",
    background: []const u8 = "",
    link: []const u8 = "",

    //
    // Writes what turns them on.
    //
    pub fn write_opens(self: CellState, gpa: Allocator, out: *ArrayList(u8)) Error!void {
        const styles = [_]struct { bool, []const u8 }{
            .{ self.bold, bold },
            .{ self.dim, dim },
            .{ self.italic, italic },
            .{ self.underline, underline },
            .{ self.strike, strikethrough },
        };
        for (styles) |style| {
            if (style[0]) {
                try out.appendSlice(gpa, style[1]);
            }
        }
        try out.appendSlice(gpa, self.foreground);
        try out.appendSlice(gpa, self.background);
        try out.appendSlice(gpa, self.link);
    }

    //
    // Writes what turns them off.
    //
    pub fn write_closes(self: CellState, gpa: Allocator, out: *ArrayList(u8)) Error!void {
        const styled = self.bold or self.dim or self.italic or self.underline or self.strike;
        const lengths = self.foreground.len + self.background.len + self.link.len;
        if (styled or lengths > 0) {
            try out.appendSlice(gpa, reset);
        }
        if (self.link.len > 0) {
            try out.appendSlice(gpa, link_end);
        }
    }

    //
    // Follows the escape sequences in `bytes`.
    //
    pub fn scan(self: *CellState, bytes: []const u8) void {
        var index: usize = 0;
        while (std.mem.findScalarPos(u8, bytes, index, 0x1b)) |start| {
            index = skip_escape(bytes, start);
            const sequence = bytes[start..index];
            if (std.mem.startsWith(u8, sequence, "\x1b[") and sequence[sequence.len - 1] == 'm') {
                self.apply(sequence);
            } else if (std.mem.startsWith(u8, sequence, "\x1b]8;")) {
                self.link = sequence;
                if (std.mem.eql(u8, sequence, link_end)) {
                    self.link = "";
                }
            }
        }
    }

    //
    // Follows one sequence that sets styles (apply_sgr).
    //
    pub fn apply(self: *CellState, sequence: []const u8) void {
        const link = self.link;
        var numbers = std.mem.splitScalar(u8, sequence[2 .. sequence.len - 1], ';');
        while (numbers.next()) |digits| {
            const number = std.fmt.parseInt(u32, digits, 10) catch {
                continue;
            };
            switch (number) {
                0 => self.* = .{ .link = link },
                1 => self.bold = true,
                2 => self.dim = true,
                3 => self.italic = true,
                4 => self.underline = true,
                9 => self.strike = true,
                22 => {
                    self.bold = false;
                    self.dim = false;
                },
                23 => self.italic = false,
                24 => self.underline = false,
                29 => self.strike = false,
                30...37, 90...97 => self.foreground = sequence,
                38 => {
                    self.foreground = sequence;
                    return;
                },
                39 => self.foreground = "",
                40...47, 100...107 => self.background = sequence,
                48 => {
                    self.background = sequence;
                    return;
                },
                49 => self.background = "",
                else => {},
            }
        }
    }
};

//
// Whether a control character starts at `index` that a terminal might act on: every one but a
// line feed and a tab, and the two bytes of an 8-bit one.
//
pub fn control_length(bytes: []const u8, index: usize) usize {
    const byte = bytes[index];
    if ((byte < 0x20 and byte != '\n' and byte != '\t') or byte == 0x7f) {
        return 1;
    }
    if (byte == 0xc2 and index + 1 < bytes.len) {
        const next = bytes[index + 1];
        if (next >= 0x80 and next <= 0x9f) {
            return 2;
        }
    }
    return 0;
}

//
// Text of the document without its own control characters and escape sequences, so that it can't
// act on the terminal (sanitize_source_text). Owned by the caller.
//
pub fn sanitized(gpa: Allocator, bytes: []const u8) Error![]u8 {
    var clean: ArrayList(u8) = .empty;
    errdefer clean.deinit(gpa);
    var index: usize = 0;
    while (index < bytes.len) {
        if (bytes[index] == 0x1b) {
            index = skip_escape(bytes, index);
            continue;
        }
        const length = control_length(bytes, index);
        if (length == 0) {
            try clean.append(gpa, bytes[index]);
            index += 1;
        }
        index += length;
    }
    return clean.toOwnedSlice(gpa);
}

//
// The base64 text of a data: address that holds a PNG, or null (extract_png_data_url_base64).
//
pub fn png_payload(source: []const u8) ?[]const u8 {
    if (!std.mem.startsWith(u8, source, "data:")) {
        return null;
    }
    const comma = std.mem.findScalar(u8, source, ',') orelse return null;
    const header = source[0..comma];
    if (!std.mem.endsWith(u8, header, ";base64")) {
        return null;
    }
    if (std.mem.find(u8, header, "image/png") == null) {
        return null;
    }
    return source[comma + 1 ..];
}

//
// Whether COLORFGBG, which some terminals set to "foreground;background", tells of a light
// background (colorfgbg_light).
//
pub fn is_light(value: []const u8) bool {
    const start = std.mem.findScalarLast(u8, value, ';') orelse return is_light_color(value);
    return is_light_color(value[start + 1 ..]);
}

//
// Whether a color's number is that of white or bright white.
//
pub fn is_light_color(digits: []const u8) bool {
    const color = std.fmt.parseInt(u8, digits, 10) catch {
        return false;
    };
    return color == 7 or color == 15;
}

//
// The terminal's text of a Markdown document (render_to_ansi). Owned by the caller.
//
pub fn render_to_ansi(gpa: Allocator, source: []const u8, theme: Theme) core.ParseError![]u8 {
    var renderer: AnsiRenderer = .{ .theme = theme };
    defer renderer.deinit(gpa);
    try core.parse(AnsiRenderer, gpa, source, terminal_options, &renderer);
    return renderer.out.toOwnedSlice(gpa);
}

test {
    _ = @import("bun-markdown-ansi.test.zig");
}
