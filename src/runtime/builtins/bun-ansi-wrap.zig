//
// Wraps text to a number of terminal columns, closing and opening again the styles and hyperlinks
// that cross a line break, for Bun.wrapAnsi. A port of wrapAnsi.cpp from Bun's src/jsc/bindings.
// Text is UTF-16 units; Latin-1 text is widened first, which changes no width.
//

const std = @import("std");
const bun_ansi = @import("bun-ansi.zig");
const bun_ansi_width = @import("bun-ansi-width.zig");

const Allocator = std.mem.Allocator;
const consume_ansi = bun_ansi.consume_ansi;
const is_escape_character = bun_ansi.is_escape_character;

//
// The options of Bun.wrapAnsi, with its defaults.
//
pub const WrapOptions = struct {
    //
    // Whether a word longer than a row is broken.
    //
    hard: bool = false,

    //
    // Whether rows break between words; when unset each row is filled to its last column.
    //
    word_wrap: bool = true,

    //
    // Whether the spaces at the ends of a row are removed.
    //
    trim: bool = true,

    //
    // Whether a code point of Ambiguous width takes one column.
    //
    ambiguous_is_narrow: bool = true,
};

//
// Returns the columns of text without its escape sequences.
//
pub fn visible_width(units: []const u16, options: *const WrapOptions) usize {
    return bun_ansi_width.utf16_width(units, true, !options.ambiguous_is_narrow);
}

//
// Returns a word without the escape sequences it starts with.
//
pub fn skip_leading_ansi(word: []const u16) []const u16 {
    if (word.len > 0 and is_escape_character(word[0])) {
        return word[consume_ansi(u16, word, 0)..];
    }
    return word;
}

//
// True when a grapheme cluster always ends before the word's first code point when a space comes
// before it, so that the widths of the row and the word add up.
//
pub fn word_starts_new_cluster(word: []const u16) bool {
    const visible = skip_leading_ansi(word);
    if (visible.len == 0) {
        return true;
    }
    const code_point = bun_ansi_width.decode_utf16(visible, 0).code_point;
    if (code_point < 0x80) {
        return true;
    }
    var state: bun_ansi_width.BreakState = .default;
    return bun_ansi_width.grapheme_break(' ', code_point, &state);
}

//
// True when the units on both sides of a seam with no space are ASCII, so that the widths of the
// row and the word add up.
//
pub fn word_seam_is_ascii(row_tail: u16, word: []const u16) bool {
    const visible = skip_leading_ansi(word);
    if (visible.len == 0) {
        return true;
    }
    return row_tail < 0x80 and visible[0] < 0x80;
}

//
// Returns the index of the first space at or after `start`, or the length when there is none.
//
pub fn next_space(units: []const u16, start: usize) usize {
    return std.mem.indexOfScalarPos(u16, units, start, ' ') orelse units.len;
}

//
// Returns the index of the space that ends the word starting at `start`, or the length. A space
// inside an escape sequence, as in a hyperlink's address, separates nothing.
//
pub fn find_word_separator(units: []const u16, start: usize) usize {
    var space = next_space(units, start);
    var index = start;
    while (index < space) {
        const escape = bun_ansi.find_escape_character(u16, units[0..space], index) orelse {
            return space;
        };
        const after = consume_ansi(u16, units, escape);
        index = @max(after, escape + 1);
        if (index > space) {
            space = next_space(units, index);
        }
    }
    return space;
}

//
// One row of wrapped text.
//
pub const Row = struct {
    //
    // The row's units, owned by the row.
    //
    units: std.ArrayList(u16) = .empty,

    //
    // How much of the row's start trim_leading_spaces has been through.
    //
    trim_scan_offset: usize = 0,

    //
    // Whether text other than spaces has been found at the row's start.
    //
    leading_trim_complete: bool = false,

    //
    // Returns the row's columns.
    //
    pub fn width(self: *const Row, options: *const WrapOptions) usize {
        return visible_width(self.units.items, options);
    }

    //
    // Removes the spaces and tabs at the row's start, keeping the escape sequences among them,
    // and returns how many columns went.
    //
    pub fn trim_leading_spaces(self: *Row) usize {
        if (self.leading_trim_complete) {
            return 0;
        }
        const data = self.units.items;
        var read = self.trim_scan_offset;
        var write = self.trim_scan_offset;
        var removed_width: usize = 0;
        while (read < data.len) {
            const unit = data[read];
            if (is_escape_character(unit)) {
                const after = consume_ansi(u16, data, read);
                @memmove(data[write..][0 .. after - read], data[read..after]);
                write += after - read;
                read = after;
            } else if (unit == ' ' or unit == '\t') {
                if (unit == ' ') {
                    removed_width += 1;
                }
                read += 1;
            } else {
                self.leading_trim_complete = true;
                break;
            }
        }
        if (write != read) {
            const rest = data.len - read;
            @memmove(data[write..][0..rest], data[read..]);
            self.units.shrinkRetainingCapacity(write + rest);
            write += rest;
        }
        self.trim_scan_offset = write;
        return removed_width;
    }

    //
    // Removes the spaces after the row's last word that has visible text, keeping the escape
    // sequences and the text of no width among them.
    //
    pub fn trim_trailing_spaces(self: *Row, options: *const WrapOptions) void {
        const data = self.units.items;
        var last_visible_end: usize = 0;
        var word_start: usize = 0;
        while (word_start <= data.len) {
            const word_end = find_word_separator(data, word_start);
            if (visible_width(data[word_start..word_end], options) > 0) {
                last_visible_end = word_end;
            }
            word_start = word_end + 1;
        }
        var write = last_visible_end;
        var read = last_visible_end;
        while (read < data.len) {
            if (is_escape_character(data[read])) {
                const after = consume_ansi(u16, data, read);
                @memmove(data[write..][0 .. after - read], data[read..after]);
                write += after - read;
                read = after;
            } else {
                if (data[read] != ' ') {
                    data[write] = data[read];
                    write += 1;
                }
                read += 1;
            }
        }
        self.units.shrinkRetainingCapacity(write);
    }
};

//
// Lays one line of the input out in rows.
//
pub const LineWrapper = struct {
    //
    // The rows so far.
    //
    rows: std.ArrayList(Row) = .empty,

    //
    // The columns of the last row, unless `width_dirty` is set.
    //
    last_row_width: usize = 0,

    //
    // Whether the last row has to be measured again.
    //
    width_dirty: bool = false,

    //
    // How many columns a row has.
    //
    columns: usize,

    //
    // The caller's options.
    //
    options: *const WrapOptions,

    //
    // Frees the rows.
    //
    pub fn deinit(self: *LineWrapper, gpa: Allocator) void {
        for (self.rows.items) |*row| {
            row.units.deinit(gpa);
        }
        self.rows.deinit(gpa);
    }

    //
    // Returns the last row.
    //
    pub fn last_row(self: *LineWrapper) *Row {
        return &self.rows.items[self.rows.items.len - 1];
    }

    //
    // Starts a row.
    //
    pub fn append_row(self: *LineWrapper, gpa: Allocator) Allocator.Error!void {
        try self.rows.append(gpa, .{});
    }

    //
    // Adds units to the last row.
    //
    pub fn append_units(
        self: *LineWrapper,
        gpa: Allocator,
        units: []const u16,
    ) Allocator.Error!void {
        try self.last_row().units.appendSlice(gpa, units);
    }

    //
    // Adds a word to the rows a code point at a time, starting a row at each full one. An escape
    // sequence is never split.
    //
    pub fn wrap_word(self: *LineWrapper, gpa: Allocator, word: []const u16) Allocator.Error!void {
        var visible = self.last_row().width(self.options);
        var index: usize = 0;
        while (index < word.len) {
            if (is_escape_character(word[index])) {
                const after = consume_ansi(u16, word, index);
                try self.append_units(gpa, word[index..after]);
                index = after;
                continue;
            }
            const decoded = bun_ansi_width.decode_utf16(word, index);
            const width = bun_ansi_width.code_point_width(
                decoded.code_point,
                !self.options.ambiguous_is_narrow,
            );
            if (visible + width > self.columns) {
                try self.append_row(gpa);
                visible = 0;
            }
            try self.append_units(gpa, word[index..][0..decoded.length]);
            visible += width;
            index += decoded.length;
            if (visible == self.columns and index < word.len) {
                try self.append_row(gpa);
                visible = 0;
            }
        }

        // A last row that holds only escape sequences joins the row before it.
        if (visible == 0 and self.last_row().units.items.len > 0 and self.rows.items.len > 1) {
            var removed = self.rows.pop().?;
            defer removed.units.deinit(gpa);
            try self.append_units(gpa, removed.units.items);
        }
    }

    //
    // Adds word `word_index` of the line to the rows.
    //
    pub fn place_word(
        self: *LineWrapper,
        gpa: Allocator,
        word: []const u16,
        word_index: usize,
    ) Allocator.Error!void {
        const options = self.options;
        const columns = self.columns;
        if (options.trim) {
            const removed_width = self.last_row().trim_leading_spaces();
            if (!self.width_dirty) {
                self.last_row_width -|= removed_width;
            }
        }
        if (self.width_dirty) {
            self.last_row_width = self.last_row().width(options);
            self.width_dirty = false;
        }
        var row_length = self.last_row_width;
        var space_precedes_word = true;
        var row_tail: u16 = ' ';
        if (word_index != 0) {
            if (row_length >= columns and (!options.word_wrap or !options.trim)) {
                try self.append_row(gpa);
                row_length = 0;
            }
            const row_units = self.last_row().units.items;
            if (row_length > 0 or !options.trim) {
                try self.append_units(gpa, &.{' '});
                row_length += 1;
            } else if (row_units.len > 0) {
                space_precedes_word = false;
                row_tail = row_units[row_units.len - 1];
            }
        }
        const word_length = visible_width(word, options);

        if (options.hard and word_length > columns) {
            const remaining_columns = columns -| row_length;
            var breaks_this_line: usize = 1;
            if (word_length > remaining_columns) {
                breaks_this_line += (word_length - remaining_columns - 1) / columns;
            }
            const breaks_next_line = (word_length - 1) / columns;
            if (breaks_next_line < breaks_this_line) {
                try self.append_row(gpa);
            }
            self.width_dirty = true;
            return self.wrap_word(gpa, word);
        }

        if (row_length + word_length > columns and row_length > 0 and word_length > 0) {
            if (!options.word_wrap and row_length < columns) {
                self.width_dirty = true;
                return self.wrap_word(gpa, word);
            }
            try self.append_row(gpa);
            row_length = 0;
        }

        if (row_length + word_length > columns and !options.word_wrap) {
            self.width_dirty = true;
            return self.wrap_word(gpa, word);
        }

        try self.append_units(gpa, word);
        var widths_add_up = word_seam_is_ascii(row_tail, word);
        if (space_precedes_word) {
            widths_add_up = word_starts_new_cluster(word);
        }
        if (widths_add_up) {
            self.last_row_width = row_length + word_length;
        } else {
            self.width_dirty = true;
        }
    }

    //
    // Lays the line out: no row at all for a line of only spaces when they are trimmed.
    //
    pub fn process_line(
        self: *LineWrapper,
        gpa: Allocator,
        line: []const u16,
    ) Allocator.Error!void {
        if (self.options.trim) {
            if (std.mem.trim(u16, line, &.{ ' ', '\t' }).len == 0) {
                return;
            }
        }
        try self.append_row(gpa);
        var word_start: usize = 0;
        var word_index: usize = 0;
        while (word_start <= line.len) {
            const word_end = find_word_separator(line, word_start);
            try self.place_word(gpa, line[word_start..word_end], word_index);
            word_start = word_end + 1;
            word_index += 1;
        }
        if (self.options.trim) {
            for (self.rows.items) |*row| {
                row.trim_trailing_spaces(self.options);
            }
        }
    }
};

//
// The style and the hyperlink that are open at a place in the rows.
//
pub const OpenState = struct {
    //
    // The last SGR code that opened a style, or null when none is open.
    //
    style: ?u32 = null,

    //
    // The parameters and the address of the open hyperlink, or null when none is open.
    //
    link: ?[]const u16 = null,
};

//
// Reads the parameters of an SGR sequence as one number that ends in `m`, or returns null.
//
pub fn parse_sgr_code(body: []const u16) ?u32 {
    var code: u32 = 0;
    for (body) |unit| {
        if (unit >= '0' and unit <= '9') {
            code = code *% 10 +% (unit - '0');
        } else if (unit == 'm') {
            return code;
        } else {
            return null;
        }
    }
    return null;
}

//
// Reads the one escape sequence at `start`, keeping the style or the hyperlink it opens or
// closes in `state`, and returns the index after it.
//
pub fn track_escape(units: []const u16, start: usize, state: *OpenState) usize {
    var body = start + 1;
    switch (units[start]) {
        0x1b => {
            if (units.len - start < 2) {
                return units.len;
            }
            const next = units[start + 1];
            body = start + 2;
            switch (next) {
                '[' => return track_csi(units, body, state),
                ']' => return track_control_string(units, body, true, state),
                'P', 'X', '^', '_' => return track_control_string(units, body, false, state),
                0x20...0x2f => {
                    if (units.len - start >= 3 and units[body] != 0x1b) {
                        return start + 3;
                    }
                    return body;
                },
                '0'...'O', 'Q'...'W', 'Y', 'Z', '\\', 0x60...0x7e => return body,
                else => return start + 1,
            }
        },
        0x9b => return track_csi(units, body, state),
        0x9d => return track_control_string(units, body, true, state),
        0x90, 0x98, 0x9e, 0x9f => return track_control_string(units, body, false, state),
        else => return body,
    }
}

//
// Reads a CSI sequence whose parameters start at `body`, keeping the style an SGR code opens or
// closes, and returns the index after it.
//
pub fn track_csi(units: []const u16, body: usize, state: *OpenState) usize {
    var end = units.len;
    for (units[body..], body..) |unit, index| {
        if (unit == 0x1b) {
            end = index;
            break;
        }
        if ((unit >= 0x40 and unit <= 0x7e) or bun_ansi.is_abort(unit)) {
            end = index + 1;
            break;
        }
    }
    if (parse_sgr_code(units[body..end])) |code| {
        if (code == 39 or code == 0) {
            state.style = null;
        } else {
            state.style = code;
        }
    }
    return end;
}

//
// Reads an OSC (`is_osc`) or another control string whose payload starts at `body`, keeping the
// hyperlink a terminated OSC 8 opens or closes, and returns the index after it.
//
pub fn track_control_string(
    units: []const u16,
    body: usize,
    is_osc: bool,
    state: *OpenState,
) usize {
    var end = units.len;
    var payload_end = units.len;
    var terminated = false;
    for (units[body..], body..) |unit, index| {
        if (unit == 0x1b) {
            payload_end = index;
            terminated = index + 1 < units.len and units[index + 1] == '\\';
            end = index;
            if (terminated) {
                end = index + 2;
            }
            break;
        }
        if ((is_osc and unit == 0x07) or unit == 0x9c) {
            payload_end = index;
            end = index + 1;
            terminated = true;
            break;
        }
        if (unit == 0x18 or unit == 0x1a) {
            payload_end = index;
            end = index + 1;
            break;
        }
    }
    const payload = units[body..payload_end];
    if (!is_osc or !terminated or payload.len < 2 or payload[0] != '8' or payload[1] != ';') {
        return end;
    }
    const link = payload[2..];
    const separator = std.mem.indexOfScalar(u16, link, ';') orelse return end;
    if (separator + 1 == link.len) {
        state.link = null;
    } else {
        state.link = link;
    }
    return end;
}

//
// Adds ASCII text to UTF-16 output.
//
pub fn append_ascii(
    gpa: Allocator,
    output: *std.ArrayList(u16),
    bytes: []const u8,
) Allocator.Error!void {
    for (bytes) |byte| {
        try output.append(gpa, byte);
    }
}

//
// Adds the escape sequence of one SGR code.
//
pub fn append_sgr(gpa: Allocator, output: *std.ArrayList(u16), code: u32) Allocator.Error!void {
    var buffer: [16]u8 = undefined;
    const text = std.fmt.bufPrint(&buffer, "\x1b[{d}m", .{code}) catch unreachable;
    try append_ascii(gpa, output, text);
}

//
// Adds the rows to the output with line feeds between them, closing the open style and hyperlink
// before each one and opening them again after it.
//
pub fn join_rows(
    gpa: Allocator,
    output: *std.ArrayList(u16),
    rows: []const Row,
) Allocator.Error!void {
    var state: OpenState = .{};
    for (rows, 0..) |*row, row_index| {
        if (row_index > 0) {
            try output.append(gpa, '\n');
            if (state.style) |code| {
                if (bun_ansi.sgr_close_code(code) != 0) {
                    try append_sgr(gpa, output, code);
                }
            }
            if (state.link) |link| {
                try append_ascii(gpa, output, "\x1b]8;");
                try output.appendSlice(gpa, link);
                try output.append(gpa, 0x07);
            }
        }
        const units = row.units.items;
        var index: usize = 0;
        while (bun_ansi.find_escape_character(u16, units, index)) |escape| {
            index = track_escape(units, escape, &state);
        }
        try output.appendSlice(gpa, units);
        if (row_index + 1 < rows.len) {
            if (state.link != null) {
                try append_ascii(gpa, output, "\x1b]8;;\x07");
            }
            if (state.style) |code| {
                const close_code = bun_ansi.sgr_close_code(code);
                if (close_code != 0) {
                    try append_sgr(gpa, output, close_code);
                }
            }
        }
    }
}

//
// Returns the text wrapped to `columns`, which is not 0, owned by the caller. Each CR, LF or
// CR LF of the input ends a line and becomes one LF.
//
pub fn wrap_ansi(
    gpa: Allocator,
    input: []const u16,
    columns: usize,
    options: *const WrapOptions,
) Allocator.Error![]u16 {
    std.debug.assert(columns > 0);
    var output: std.ArrayList(u16) = .empty;
    defer output.deinit(gpa);
    try output.ensureTotalCapacity(gpa, input.len + input.len / 10);
    var line_start: usize = 0;
    while (line_start <= input.len) {
        const found = std.mem.indexOfAnyPos(u16, input, line_start, &.{ '\n', '\r' });
        const line_end = found orelse input.len;
        if (line_start > 0) {
            try output.append(gpa, '\n');
        }
        var wrapper: LineWrapper = .{ .columns = columns, .options = options };
        defer wrapper.deinit(gpa);
        try wrapper.process_line(gpa, input[line_start..line_end]);
        try join_rows(gpa, &output, wrapper.rows.items);
        line_start = line_end + 1;
        if (std.mem.startsWith(u16, input[line_end..], &.{ '\r', '\n' })) {
            line_start += 1;
        }
    }
    return try output.toOwnedSlice(gpa);
}

test {
    _ = @import("bun-ansi-wrap.test.zig");
}
