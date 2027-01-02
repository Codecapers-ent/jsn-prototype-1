//
// Cuts a range of terminal columns out of text, keeping the styles and hyperlinks open at each
// place and adding an ellipsis where text went, for Bun.sliceAnsi. A port of sliceAnsi.cpp from
// Bun's src/jsc/bindings. Text is UTF-16 units; Latin-1 text is widened first, which changes no
// width.
//

const std = @import("std");
const bun_ansi = @import("bun-ansi.zig");
const bun_ansi_width = @import("bun-ansi-width.zig");

const Allocator = std.mem.Allocator;
const BreakState = bun_ansi_width.BreakState;
const ClusterWidth = bun_ansi_width.ClusterWidth;
const is_sgr_end_code = bun_ansi.is_sgr_end_code;
const sgr_close_code = bun_ansi.sgr_close_code;

//
// The end of a slice that goes on to the end of the text.
//
pub const unbounded: usize = std.math.maxInt(usize);

//
// The most SGR parameters that are read; a sequence with more is not tracked.
//
pub const parameter_max: usize = 32;

//
// The most styles that are open at once: how many different slots sgr_slot returns.
//
pub const style_max: usize = 18;

//
// Returns the slot of the style an SGR code opens: a style replaces the one in its slot. A slot
// is the code that closes the style, or the opening code where one code closes two styles.
//
pub fn sgr_slot(open_code: u32) u32 {
    const close = sgr_close_code(open_code);
    return switch (close) {
        22, 23, 24, 54 => open_code,
        else => close,
    };
}

//
// The sequence that opens a style.
//
pub const OpenSequence = struct {
    //
    // The sequence as the input has it, when it was kept whole.
    //
    raw: ?[]const u16 = null,

    //
    // Whether the sequence starts with the 8-bit CSI rather than ESC and a bracket.
    //
    is_c1: bool = false,

    //
    // The sequence's SGR parameters.
    //
    codes: [5]u32 = @splat(0),

    //
    // How many parameters there are.
    //
    count: u8 = 0,

    //
    // Adds the sequence to the output.
    //
    pub fn append_to(
        self: *const OpenSequence,
        gpa: Allocator,
        output: *std.ArrayList(u16),
    ) Allocator.Error!void {
        if (self.raw) |units| {
            return output.appendSlice(gpa, units);
        }
        if (self.is_c1) {
            try output.append(gpa, 0x9b);
        } else {
            try output.appendSlice(gpa, &.{ 0x1b, '[' });
        }
        for (self.codes[0..self.count], 0..) |code, index| {
            if (index > 0) {
                try output.append(gpa, ';');
            }
            try append_number(gpa, output, code);
        }
        try output.append(gpa, 'm');
    }
};

//
// Adds a number in decimal to the output.
//
pub fn append_number(
    gpa: Allocator,
    output: *std.ArrayList(u16),
    number: u32,
) Allocator.Error!void {
    var buffer: [10]u8 = undefined;
    const text = std.fmt.bufPrint(&buffer, "{d}", .{number}) catch unreachable;
    for (text) |byte| {
        try output.append(gpa, byte);
    }
}

//
// One open style.
//
pub const Style = struct {
    //
    // The style's slot.
    //
    slot: u32,

    //
    // The SGR code that closes the style: 0, a full reset, when none is known.
    //
    close_code: u32,

    //
    // The sequence that opens the style.
    //
    open: OpenSequence,
};

//
// The styles open at a place in the text, in the order they were opened.
//
pub const StyleState = struct {
    //
    // The open styles.
    //
    styles: [style_max]Style = undefined,

    //
    // How many styles are open.
    //
    count: usize = 0,

    //
    // Returns the open styles.
    //
    pub fn open_styles(self: *const StyleState) []const Style {
        return self.styles[0..self.count];
    }

    //
    // Closes every style that `code` closes.
    //
    pub fn apply_end(self: *StyleState, code: u32) void {
        var kept: usize = 0;
        for (0..self.count) |index| {
            if (self.styles[index].close_code != code) {
                self.styles[kept] = self.styles[index];
                kept += 1;
            }
        }
        self.count = kept;
    }

    //
    // Opens a style, in place of the one in its slot.
    //
    pub fn apply_start(self: *StyleState, opened_code: u32, open: OpenSequence) void {
        const slot = sgr_slot(opened_code);
        var kept: usize = 0;
        for (0..self.count) |index| {
            if (self.styles[index].slot != slot) {
                self.styles[kept] = self.styles[index];
                kept += 1;
            }
        }
        self.styles[kept] = .{
            .slot = slot,
            .close_code = sgr_close_code(opened_code),
            .open = open,
        };
        self.count = kept + 1;
    }

    //
    // Adds the sequences that open the styles.
    //
    pub fn append_open(
        self: *const StyleState,
        gpa: Allocator,
        output: *std.ArrayList(u16),
    ) Allocator.Error!void {
        for (self.open_styles()) |*style| {
            try style.open.append_to(gpa, output);
        }
    }

    //
    // Adds the sequences that close the styles, last opened first and each sequence once.
    //
    pub fn append_close(
        self: *const StyleState,
        gpa: Allocator,
        output: *std.ArrayList(u16),
    ) Allocator.Error!void {
        var index = self.count;
        while (index > 0) {
            index -= 1;
            const code = self.styles[index].close_code;
            var already_closed = false;
            for (self.styles[index + 1 .. self.count]) |*later| {
                already_closed = already_closed or later.close_code == code;
            }
            if (!already_closed) {
                const close: OpenSequence = .{ .codes = .{ code, 0, 0, 0, 0 }, .count = 1 };
                try close.append_to(gpa, output);
            }
        }
    }
};

//
// The parameters of an SGR sequence. An empty one is 0.
//
pub const SgrParameters = struct {
    //
    // The parameters.
    //
    values: [parameter_max]u32 = undefined,

    //
    // How many parameters there are.
    //
    count: usize = 0,

    //
    // Whether there were more than parameter_max.
    //
    overflow: bool = false,

    //
    // Whether a colon separates two of them, which leaves the sequence untracked.
    //
    has_colon: bool = false,

    //
    // Adds a parameter, or notes that there is no room for it.
    //
    pub fn append(self: *SgrParameters, value: u32) void {
        if (self.count >= parameter_max) {
            self.overflow = true;
            return;
        }
        self.values[self.count] = value;
        self.count += 1;
    }

    //
    // Returns how many parameters the colour at `index`, a 38, 48 or 58, takes: 3 for a colour
    // of the palette, 5 for one of red, green and blue, and 1 for anything else.
    //
    pub fn color_length(self: *const SgrParameters, index: usize) usize {
        if (index + 2 < self.count and self.values[index + 1] == 5) {
            return 3;
        }
        if (index + 4 < self.count and self.values[index + 1] == 2) {
            return 5;
        }
        return 1;
    }
};

//
// Returns the parameters of an SGR sequence, its introducer and its final `m` included.
//
pub fn parse_sgr_parameters(sequence: []const u16) SgrParameters {
    var start: usize = 2;
    if (sequence[0] == 0x9b) {
        start = 1;
    }
    var parameters: SgrParameters = .{};
    var current: u32 = 0;
    for (sequence[start .. sequence.len - 1]) |unit| {
        if (unit >= '0' and unit <= '9') {
            if (current < 100000) {
                current = current * 10 + (unit - '0');
            }
        } else if (unit == ';' or unit == ':') {
            if (unit == ':') {
                parameters.has_colon = true;
            }
            parameters.append(current);
            if (parameters.overflow) {
                return parameters;
            }
            current = 0;
        } else {
            break;
        }
    }
    parameters.append(current);
    return parameters;
}

//
// True for a code that starts a foreground, background or underline colour.
//
pub fn is_color_code(code: u32) bool {
    return code == 38 or code == 48 or code == 58;
}

//
// Applies an SGR sequence to the open styles, each of its codes in turn.
//
pub fn apply_sgr(state: *StyleState, sequence: []const u16) void {
    const parameters = parse_sgr_parameters(sequence);
    if (parameters.has_colon or parameters.overflow) {
        state.apply_start(parameters.values[0], .{ .raw = sequence });
        return;
    }
    const is_c1 = sequence[0] == 0x9b;
    var index: usize = 0;
    while (index < parameters.count) {
        const code = parameters.values[index];
        var length: usize = 1;
        if (code == 0) {
            state.count = 0;
        } else if (is_sgr_end_code(code)) {
            state.apply_end(code);
        } else {
            if (is_color_code(code)) {
                length = parameters.color_length(index);
            }
            var open: OpenSequence = .{ .is_c1 = is_c1, .count = @intCast(length) };
            @memcpy(open.codes[0..length], parameters.values[index..][0..length]);
            state.apply_start(code, open);
        }
        index += length;
    }
}

//
// True when an SGR sequence past the slice's end closes an open style and opens none, so that it
// stays in the slice.
//
pub fn closes_only(parameters: *const SgrParameters, state: *const StyleState) bool {
    var has_closing_effect = false;
    for (parameters.values[0..parameters.count]) |code| {
        if (code == 0) {
            has_closing_effect = has_closing_effect or state.count > 0;
        } else if (is_sgr_end_code(code)) {
            for (state.open_styles()) |*style| {
                has_closing_effect = has_closing_effect or style.close_code == code;
            }
        } else {
            return false;
        }
    }
    return has_closing_effect;
}

//
// How a hyperlink's sequence ends.
//
pub const Terminator = enum {
    bell,
    escape_backslash,
    c1_st,
};

//
// An OSC 8 sequence, which opens or closes a hyperlink.
//
pub const Hyperlink = struct {
    //
    // The whole sequence.
    //
    sequence: []const u16,

    //
    // Whether it opens a link: its address is not empty.
    //
    is_open: bool,

    //
    // Whether it starts with the 8-bit OSC rather than ESC and a bracket.
    //
    is_c1: bool,

    //
    // How it ends.
    //
    terminator: Terminator,

    //
    // Adds the sequence that closes the link, which starts and ends as this one does.
    //
    pub fn append_close(
        self: *const Hyperlink,
        gpa: Allocator,
        output: *std.ArrayList(u16),
    ) Allocator.Error!void {
        if (self.is_c1) {
            try output.append(gpa, 0x9d);
        } else {
            try output.appendSlice(gpa, &.{ 0x1b, ']' });
        }
        try output.appendSlice(gpa, &.{ '8', ';', ';' });
        switch (self.terminator) {
            .bell => try output.append(gpa, 0x07),
            .escape_backslash => try output.appendSlice(gpa, &.{ 0x1b, '\\' }),
            .c1_st => try output.append(gpa, 0x9c),
        }
    }
};

//
// What an escape sequence does to the slice.
//
pub const SequenceKind = union(enum) {
    //
    // An SGR sequence, which changes the style.
    //
    sgr,

    //
    // A sequence that opens or closes a hyperlink.
    //
    hyperlink: Hyperlink,

    //
    // Any other sequence.
    //
    control,
};

//
// An escape sequence of the input.
//
pub const Sequence = struct {
    //
    // The index after the sequence.
    //
    end: usize,

    //
    // What the sequence does.
    //
    kind: SequenceKind,
};

//
// Reads the CSI sequence at `start`, or returns null when none is there.
//
pub fn parse_csi(units: []const u16, start: usize) ?Sequence {
    var index = start + 1;
    if (units[start] == 0x1b) {
        if (units.len - start < 2 or units[start + 1] != '[') {
            return null;
        }
        index = start + 2;
    } else if (units[start] != 0x9b) {
        return null;
    }
    var is_canonical = true;
    while (index < units.len) {
        const unit = units[index];
        if (unit >= 0x40 and unit <= 0x7e) {
            if (unit == 'm' and is_canonical) {
                return .{ .end = index + 1, .kind = .sgr };
            }
            return .{ .end = index + 1, .kind = .control };
        }
        if (bun_ansi.is_abort(unit)) {
            return .{ .end = index + 1, .kind = .control };
        }
        if (unit == 0x1b) {
            return .{ .end = index, .kind = .control };
        }
        if (unit < '0' or unit > ';') {
            is_canonical = false;
        }
        index += 1;
    }
    return .{ .end = units.len, .kind = .control };
}

//
// Reads the escape at `start` that is no CSI, OSC or control string: two units, or three with an
// intermediate byte. Returns the index after it, or null when only the ESC is a control
// character, or when it introduces a longer sequence that is malformed.
//
pub fn parse_short_escape(units: []const u16, start: usize) ?usize {
    const index = start + 1;
    if (index == units.len) {
        return units.len;
    }
    switch (units[index]) {
        0x1b => return index,
        '[', ']', 'P', 'X', '^', '_' => return null,
        0x20...0x2f => {
            if (index + 1 == units.len) {
                return units.len;
            }
            if (units[index + 1] == 0x1b) {
                return index + 1;
            }
            return index + 2;
        },
        '0'...'O', 'Q'...'W', 'Y', 'Z', '\\', 0x60...0x7e => return index + 1,
        else => return null,
    }
}

//
// Reads the hyperlink sequence at `start`, or returns null when none is there or it is cut short.
//
pub fn parse_hyperlink(units: []const u16, start: usize) ?Sequence {
    const is_c1 = units[start] == 0x9d;
    var parameters = start + 4;
    if (is_c1) {
        parameters = start + 3;
        if (!std.mem.startsWith(u16, units[start..], &.{ 0x9d, '8', ';' })) {
            return null;
        }
    } else if (!std.mem.startsWith(u16, units[start..], &.{ 0x1b, ']', '8', ';' })) {
        return null;
    }
    var index = parameters;
    while (index < units.len and units[index] != ';') {
        if (units[index] == 0x07 or units[index] == 0x1b or bun_ansi.is_abort(units[index])) {
            return null;
        }
        index += 1;
    }
    if (index >= units.len) {
        return null;
    }
    const address = index + 1;
    for (units[address..], address..) |unit, position| {
        var end = position + 1;
        var terminator: Terminator = .bell;
        switch (unit) {
            0x07 => {},
            0x9c => terminator = .c1_st,
            0x1b => {
                if (end >= units.len or units[end] != '\\') {
                    return null;
                }
                terminator = .escape_backslash;
                end += 1;
            },
            0x18, 0x1a => return null,
            else => continue,
        }
        const link: Hyperlink = .{
            .sequence = units[start..end],
            .is_open = position > address,
            .is_c1 = is_c1,
            .terminator = terminator,
        };
        return .{ .end = end, .kind = .{ .hyperlink = link } };
    }
    return null;
}

//
// Reads the OSC, DCS, SOS, PM, APC or lone ST at `start` and returns the index after it. Returns
// null when none is there and when it never ends, so that its introducer alone is text of no
// width and the rest stays visible.
//
pub fn parse_control_string(units: []const u16, start: usize) ?usize {
    var index = start + 1;
    var ends_at_bell = false;
    switch (units[start]) {
        0x1b => {
            if (units.len - start < 2) {
                return null;
            }
            index = start + 2;
            switch (units[start + 1]) {
                ']' => ends_at_bell = true,
                'P', 'X', '^', '_' => {},
                '\\' => return index,
                else => return null,
            }
        },
        0x9d => ends_at_bell = true,
        0x90, 0x98, 0x9e, 0x9f => {},
        0x9c => return index,
        else => return null,
    }
    for (units[index..], index..) |unit, position| {
        if (unit == 0x1b) {
            if (position + 1 < units.len and units[position + 1] == '\\') {
                return position + 2;
            }
            return position;
        }
        if ((ends_at_bell and unit == 0x07) or bun_ansi.is_abort(unit)) {
            return position + 1;
        }
    }
    return null;
}

//
// Reads the escape sequence at `start`, or returns null when none is there.
//
pub fn parse_sequence(units: []const u16, start: usize) ?Sequence {
    const unit = units[start];
    if (unit == 0x1b or unit == 0x9d) {
        if (parse_hyperlink(units, start)) |found| {
            return found;
        }
    }
    if (parse_control_string(units, start)) |end| {
        return .{ .end = end, .kind = .control };
    }
    if (parse_csi(units, start)) |found| {
        return found;
    }
    if (unit == 0x1b) {
        if (parse_short_escape(units, start)) |end| {
            return .{ .end = end, .kind = .control };
        }
    }
    return null;
}

//
// Returns how many units at the start of the text are printable ASCII.
//
pub fn printable_prefix(units: []const u16) usize {
    for (units, 0..) |unit, index| {
        if (unit < 0x20 or unit > 0x7e) {
            return index;
        }
    }
    return units.len;
}

//
// The columns to cut, once both ends are known.
//
pub const SliceBounds = struct {
    //
    // The first column.
    //
    start: usize,

    //
    // The column after the last one.
    //
    end: usize,

    //
    // Whether text before `start` is cut.
    //
    cut_start: bool,

    //
    // Whether text from `end` on is cut.
    //
    cut_end: bool,
};

//
// Returns the columns a slice covers in text of `total_width` columns, a negative end counting
// back from it, or null when it covers none.
//
pub fn resolve_bounds(start: f64, end: f64, total_width: usize) ?SliceBounds {
    const total: f64 = @floatFromInt(total_width);
    var from = start;
    if (start < 0) {
        from = @max(total + start, 0);
    }
    var to = end;
    if (end < 0) {
        to = total + end;
    }
    to = @min(to, total);
    if (!(to > from)) {
        return null;
    }
    const first: usize = @intFromFloat(from);
    const last: usize = @intFromFloat(to);
    return .{
        .start = first,
        .end = last,
        .cut_start = first > 0,
        .cut_end = last < total_width,
    };
}

//
// Finds where grapheme clusters start in text that is read a code point at a time.
//
pub const ClusterWalker = struct {
    //
    // The cluster in progress.
    //
    cluster: ClusterWidth = .{},

    //
    // The last visible code point, or null before the first and after a run of printable ASCII.
    //
    previous: ?u21 = null,

    //
    // What the break rules carry between pairs.
    //
    break_state: BreakState = .default,

    //
    // True when a code point starts a cluster. CR and LF start one each, and CR LF is one.
    //
    pub fn starts_cluster(self: *ClusterWalker, code_point: u21) bool {
        const previous = self.previous orelse return true;
        if (previous == '\r' and code_point == '\n') {
            return false;
        }
        if (previous == '\r' or previous == '\n' or code_point == '\r' or code_point == '\n') {
            self.break_state = .default;
            return true;
        }
        return bun_ansi_width.grapheme_break(previous, code_point, &self.break_state);
    }
};

//
// Returns the columns of text whose escape sequences parse_sequence reads.
//
pub fn total_width_of(units: []const u16, ambiguous_as_wide: bool) usize {
    var walker: ClusterWalker = .{};
    var total: usize = 0;
    var index: usize = 0;
    while (index < units.len) {
        if (bun_ansi.is_escape_character(units[index]) or units[index] == 0x9c) {
            if (parse_sequence(units, index)) |found| {
                index = found.end;
                continue;
            }
        }
        const decoded = bun_ansi_width.decode_utf16(units, index);
        if (walker.starts_cluster(decoded.code_point)) {
            total += walker.cluster.width();
            walker.cluster.reset(decoded.code_point, ambiguous_as_wide);
        } else {
            walker.cluster.add(decoded.code_point, ambiguous_as_wide);
        }
        walker.previous = decoded.code_point;
        index += decoded.length;
    }
    return total + walker.cluster.width();
}

//
// An escape sequence after the last visible code point, held until the next one shows whether
// the sequence is inside a cluster or past the slice's end.
//
pub const Pending = struct {
    //
    // The sequence's units.
    //
    units: []const u16,

    //
    // What the sequence does.
    //
    kind: SequenceKind,
};

//
// What slice_ansi gives back.
//
pub const SliceResult = union(enum) {
    //
    // The whole input.
    //
    unchanged,

    //
    // The ellipsis alone.
    //
    ellipsis,

    //
    // No text at all.
    //
    empty,

    //
    // New text, owned by the caller.
    //
    units: []u16,
};

//
// What a place past the slice's end needs to take the text after it back out.
//
pub const Mark = struct {
    //
    // The output's length at the place.
    //
    length: usize,

    //
    // The styles open there.
    //
    styles: StyleState,

    //
    // The hyperlink open there.
    //
    link: ?Hyperlink,
};

//
// Walks the text once and writes the columns of the slice. `position` moves on only where a
// cluster starts, so it is right wherever a decision is made.
//
pub const SliceWriter = struct {
    //
    // The text to cut.
    //
    input: []const u16,

    //
    // The first column of text to keep.
    //
    start: usize,

    //
    // The column after the last one to keep, or `unbounded`.
    //
    end: usize,

    //
    // `end` with the columns set aside for an end ellipsis that may not be needed.
    //
    zone_end: usize,

    //
    // The text that stands for what was cut.
    //
    ellipsis: []const u16,

    //
    // The ellipsis's columns.
    //
    ellipsis_width: usize,

    //
    // Whether the slice starts with the ellipsis.
    //
    start_ellipsis: bool = false,

    //
    // Whether the slice ends with the ellipsis, unless the walk finds that nothing was cut.
    //
    end_ellipsis: bool = false,

    //
    // Whether a code point of Ambiguous width takes two columns.
    //
    ambiguous_as_wide: bool,

    //
    // The slice so far.
    //
    output: std.ArrayList(u16) = .empty,

    //
    // The styles open at the walk's place.
    //
    styles: StyleState = .{},

    //
    // The hyperlink open at the walk's place.
    //
    link: ?Hyperlink = null,

    //
    // The walk's index in the input.
    //
    index: usize = 0,

    //
    // The column where the next cluster starts.
    //
    position: usize = 0,

    //
    // Whether the walk has reached the slice's first column.
    //
    include: bool = false,

    //
    // The cluster in progress.
    //
    walker: ClusterWalker = .{},

    //
    // The sequences since the last visible code point.
    //
    pending: std.ArrayList(Pending) = .empty,

    //
    // The place where the columns set aside for the end ellipsis start, once it is reached.
    //
    mark: ?Mark = null,

    //
    // Whether there is visible text past the slice's end.
    //
    saw_cut_end: bool = false,

    //
    // Whether the walk is in text of no width right at the slice's end.
    //
    past_end: bool = false,

    //
    // Frees the writer's lists.
    //
    pub fn deinit(self: *SliceWriter, gpa: Allocator) void {
        self.output.deinit(gpa);
        self.pending.deinit(gpa);
    }

    //
    // Applies and writes the pending sequences. With `close_only`, past the slice's end, only the
    // ones that close something open stay.
    //
    pub fn flush_pending(
        self: *SliceWriter,
        gpa: Allocator,
        close_only: bool,
    ) Allocator.Error!void {
        for (self.pending.items) |*held| {
            switch (held.kind) {
                .sgr => {
                    if (close_only) {
                        const parameters = parse_sgr_parameters(held.units);
                        if (parameters.overflow or parameters.has_colon or
                            !closes_only(&parameters, &self.styles))
                        {
                            continue;
                        }
                    }
                    apply_sgr(&self.styles, held.units);
                },
                .hyperlink => |link| {
                    if (close_only and (link.is_open or self.link == null)) {
                        continue;
                    }
                    self.apply_link(link);
                },
                .control => {
                    if (close_only) {
                        continue;
                    }
                },
            }
            try self.output.appendSlice(gpa, held.units);
        }
        self.pending.clearRetainingCapacity();
    }

    //
    // Makes a hyperlink sequence's link the open one, or none.
    //
    pub fn apply_link(self: *SliceWriter, link: Hyperlink) void {
        if (link.is_open) {
            self.link = link;
        } else {
            self.link = null;
        }
    }

    //
    // Starts the slice: opens what is open at its first column.
    //
    pub fn begin_include(self: *SliceWriter, gpa: Allocator) Allocator.Error!void {
        self.include = true;
        try self.styles.append_open(gpa, &self.output);
        if (self.start_ellipsis) {
            try self.output.appendSlice(gpa, self.ellipsis);
        }
        if (self.link) |link| {
            try self.output.appendSlice(gpa, link.sequence);
        }
    }

    //
    // Notes the place where the columns set aside for the end ellipsis start.
    //
    pub fn enter_zone(self: *SliceWriter) void {
        if (self.mark == null) {
            self.mark = .{
                .length = self.output.items.len,
                .styles = self.styles,
                .link = self.link,
            };
        }
    }

    //
    // True when the walk is at or past the end of the slice and the zone after it.
    //
    pub fn at_zone_end(self: *const SliceWriter) bool {
        return self.end != unbounded and self.position >= self.zone_end;
    }

    //
    // Takes the visible code point at the walk's index. Returns false when the walk is over.
    //
    pub fn take_visible(self: *SliceWriter, gpa: Allocator) Allocator.Error!bool {
        const decoded = bun_ansi_width.decode_utf16(self.input, self.index);
        const code_point = decoded.code_point;
        const units = self.input[self.index..][0..decoded.length];
        if (self.walker.starts_cluster(code_point)) {
            if (self.walker.previous != null) {
                self.position += self.walker.cluster.width();
            }
            if (self.at_zone_end()) {
                // Text of no width right at the end is no cut: an ellipsis must wait for more.
                const width = bun_ansi_width.code_point_width(code_point, self.ambiguous_as_wide);
                if (self.ellipsis_width == 0 or self.position > self.zone_end or width > 0) {
                    self.saw_cut_end = true;
                    try self.flush_pending(gpa, true);
                    return false;
                }
                self.past_end = true;
            } else {
                if (!self.include and self.position >= self.start) {
                    try self.begin_include(gpa);
                }
                if (self.include) {
                    try self.flush_pending(gpa, false);
                    if (self.position >= self.end) {
                        self.enter_zone();
                    }
                    try self.output.appendSlice(gpa, units);
                }
            }
            self.walker.cluster.reset(code_point, self.ambiguous_as_wide);
        } else {
            if (self.include and !self.past_end) {
                try self.flush_pending(gpa, false);
                try self.output.appendSlice(gpa, units);
            }
            self.walker.cluster.add(code_point, self.ambiguous_as_wide);
        }
        self.walker.previous = code_point;
        self.index += decoded.length;
        return true;
    }

    //
    // Takes `length` units of printable ASCII, one column each, after ending the cluster in
    // progress. Returns false when the walk is over.
    //
    pub fn take_ascii(self: *SliceWriter, gpa: Allocator, length: usize) Allocator.Error!bool {
        if (self.walker.previous != null) {
            self.position += self.walker.cluster.width();
            self.walker.previous = null;
            if (self.at_zone_end()) {
                self.saw_cut_end = true;
                try self.flush_pending(gpa, true);
                return false;
            }
        }
        var left = length;
        if (!self.include and self.position < self.start) {
            const skipped = @min(self.start - self.position, left);
            self.index += skipped;
            self.position += skipped;
            left -= skipped;
        }
        if (left == 0) {
            return true;
        }
        if (!self.include) {
            try self.begin_include(gpa);
        }
        try self.flush_pending(gpa, false);
        const taken = @min(self.zone_end -| self.position, left);
        const units = self.input[self.index..][0..taken];
        const before_zone = @min(self.end -| self.position, taken);
        try self.output.appendSlice(gpa, units[0..before_zone]);
        if (taken > before_zone) {
            self.enter_zone();
            try self.output.appendSlice(gpa, units[before_zone..]);
        }
        self.index += taken;
        self.position += taken;
        if (self.at_zone_end()) {
            self.saw_cut_end = true;
            return false;
        }
        return true;
    }

    //
    // Walks the input until the slice is complete.
    //
    pub fn walk(self: *SliceWriter, gpa: Allocator) Allocator.Error!void {
        while (self.index < self.input.len) {
            // No text past the slice's end is looked at, save the few units that decide it.
            var scan_end = self.input.len;
            if (self.end != unbounded) {
                const budget = (self.zone_end -| self.position) + 4;
                scan_end = @min(self.index + budget, self.input.len);
            }
            const scanned = self.input[0..scan_end];
            const escape = bun_ansi.find_escape_character(u16, scanned, self.index);
            const run_end = escape orelse scan_end;

            // The run's last ASCII unit is left to take_visible, as a mark may join it.
            const ascii_length = printable_prefix(self.input[self.index..run_end]);
            if (ascii_length > 1) {
                if (!try self.take_ascii(gpa, ascii_length - 1)) {
                    return;
                }
            }
            while (self.index < run_end) {
                if (!try self.take_visible(gpa)) {
                    return;
                }
            }
            if (self.index >= self.input.len) {
                return;
            }
            const unit = self.input[self.index];
            if (bun_ansi.is_escape_character(unit) or unit == 0x9c) {
                if (parse_sequence(self.input, self.index)) |found| {
                    try self.take_sequence(gpa, found);
                    continue;
                }
            }
            if (!try self.take_visible(gpa)) {
                return;
            }
        }
    }

    //
    // Takes an escape sequence at the walk's index: applied at once before the slice starts, and
    // held until the next visible code point within it.
    //
    pub fn take_sequence(
        self: *SliceWriter,
        gpa: Allocator,
        found: Sequence,
    ) Allocator.Error!void {
        const units = self.input[self.index..found.end];
        if (self.include) {
            try self.pending.append(gpa, .{ .units = units, .kind = found.kind });
        } else {
            switch (found.kind) {
                .sgr => apply_sgr(&self.styles, units),
                .hyperlink => |link| self.apply_link(link),
                .control => {},
            }
        }
        self.index = found.end;
    }

    //
    // Ends the slice after the walk and returns it. `cut_start` says that text before the slice
    // was cut, and `first` is the slice's first column before any ellipsis took its place.
    //
    pub fn finish(
        self: *SliceWriter,
        gpa: Allocator,
        cut_start: bool,
        first: usize,
    ) Allocator.Error!SliceResult {
        const reached_end = !self.saw_cut_end;
        const last_cluster_column = self.position;
        const has_previous = self.walker.previous != null;
        if (reached_end) {
            if (has_previous) {
                self.position += self.walker.cluster.width();
            }
            if (self.end != unbounded and self.position > self.zone_end) {
                self.saw_cut_end = true;
            }
        }

        // Text was cut and no ellipsis fits beside what is left.
        if (self.ellipsis_width > 0) {
            const no_room = !self.include or (!self.start_ellipsis and !self.end_ellipsis);
            const reached_first = self.position > first or
                (has_previous and last_cluster_column >= first);
            if (no_room and (self.saw_cut_end or (cut_start and reached_first))) {
                return .ellipsis;
            }
        }
        if (!self.include) {
            return .empty;
        }

        // The columns set aside for the end ellipsis go when text was cut and stay when not.
        var discarded_zone = false;
        if (self.zone_end != self.end) {
            if (!self.saw_cut_end) {
                self.end_ellipsis = false;
            } else if (self.mark) |*mark| {
                self.output.shrinkRetainingCapacity(mark.length);
                self.styles = mark.styles;
                self.link = mark.link;
                discarded_zone = true;
            }
        }
        if (reached_end and !discarded_zone) {
            try self.flush_pending(gpa, self.at_zone_end());
        }
        if (self.link) |link| {
            try link.append_close(gpa, &self.output);
        }
        if (self.end_ellipsis) {
            try self.output.appendSlice(gpa, self.ellipsis);
        }
        try self.styles.append_close(gpa, &self.output);
        if (self.output.items.len == 0) {
            return .empty;
        }
        return .{ .units = try self.output.toOwnedSlice(gpa) };
    }
};

//
// Returns columns `start` to `end` of the input, as integers in doubles that count back from the
// text's end when negative. The ellipsis, when it has any width, takes the place of text that is
// cut on either side, within the range.
//
pub fn slice_ansi(
    gpa: Allocator,
    input: []const u16,
    start: f64,
    end: f64,
    ellipsis: []const u16,
    ambiguous_as_wide: bool,
) Allocator.Error!SliceResult {
    if (input.len == 0) {
        return .empty;
    }
    const ellipsis_width = bun_ansi_width.utf16_width(ellipsis, true, ambiguous_as_wide);
    const end_is_infinite = !std.math.isFinite(end);
    if (start == 0 and end_is_infinite and end > 0 and ellipsis_width == 0) {
        return .unchanged;
    }

    // Printable ASCII that covers the whole range is cut by index.
    const counts_forward = start >= 0 and end >= 0;
    var scan_length = input.len;
    if (counts_forward and !end_is_infinite) {
        const cap = end + 2;
        if (cap < @as(f64, @floatFromInt(input.len))) {
            scan_length = @intFromFloat(cap);
        }
    }
    const ascii_prefix = printable_prefix(input[0..scan_length]);
    const is_all_ascii = ascii_prefix == input.len;
    const is_in_prefix = counts_forward and end < @as(f64, @floatFromInt(ascii_prefix));
    if (is_all_ascii or is_in_prefix) {
        const bounds = resolve_bounds(start, end, ascii_prefix) orelse return .empty;
        const cut_end = !is_all_ascii or bounds.cut_end;
        return slice_ascii(gpa, input, &bounds, cut_end, ellipsis, ellipsis_width);
    }

    const input_width_max = @as(f64, @floatFromInt(input.len)) * 2;
    var first: usize = 0;
    var last: usize = unbounded;
    var cut_end: ?bool = false;
    if (counts_forward) {
        if (start > input_width_max) {
            return .empty;
        }
        first = @intFromFloat(start);
        if (end <= input_width_max) {
            last = @intFromFloat(end);
            if (last <= first) {
                return .empty;
            }
            cut_end = null;
        }
    } else {
        const total = total_width_of(input, ambiguous_as_wide);
        const bounds = resolve_bounds(start, end, total) orelse return .empty;
        first = bounds.start;
        cut_end = bounds.cut_end;
        if (bounds.cut_end) {
            last = bounds.end;
        }
    }

    var writer: SliceWriter = .{
        .input = input,
        .start = first,
        .end = last,
        .zone_end = last,
        .ellipsis = ellipsis,
        .ellipsis_width = ellipsis_width,
        .ambiguous_as_wide = ambiguous_as_wide,
    };
    defer writer.deinit(gpa);
    if (ellipsis_width > 0) {
        if (first > 0 and ellipsis_width < writer.end - writer.start) {
            writer.start_ellipsis = true;
            writer.start += ellipsis_width;
        }
        const has_room = ellipsis_width < writer.end - writer.start;
        if (cut_end) |is_cut| {
            if (is_cut and has_room) {
                writer.end_ellipsis = true;
                writer.end -= ellipsis_width;
                writer.zone_end = writer.end;
            }
            if ((first > 0 or is_cut) and !writer.start_ellipsis and !writer.end_ellipsis) {
                return .ellipsis;
            }
        } else if (has_room) {
            writer.end_ellipsis = true;
            writer.end -= ellipsis_width;
        }
    }
    try writer.output.ensureTotalCapacity(gpa, @min(input.len, writer.zone_end));

    // The printable ASCII before the slice is passed over, save its last unit.
    writer.position = @min(writer.start, ascii_prefix -| 1);
    writer.index = writer.position;
    try writer.walk(gpa);
    return writer.finish(gpa, first > 0, first);
}

//
// Cuts text whose range is all printable ASCII, adding the ellipsis where it fits.
//
pub fn slice_ascii(
    gpa: Allocator,
    input: []const u16,
    bounds: *const SliceBounds,
    cut_end: bool,
    ellipsis: []const u16,
    ellipsis_width: usize,
) Allocator.Error!SliceResult {
    if (!bounds.cut_start and !cut_end) {
        return .unchanged;
    }
    var start = bounds.start;
    var end = bounds.end;
    var before: []const u16 = &.{};
    var after: []const u16 = &.{};
    if (ellipsis_width > 0) {
        const at_start = bounds.cut_start and ellipsis_width < end - start;
        if (at_start) {
            start += ellipsis_width;
            before = ellipsis;
        }
        const at_end = cut_end and ellipsis_width < end - start;
        if (at_end) {
            end -= ellipsis_width;
            after = ellipsis;
        }
        if (!at_start and !at_end) {
            return .ellipsis;
        }
    }
    const parts = [_][]const u16{ before, input[start..end], after };
    return .{ .units = try std.mem.concat(gpa, u16, &parts) };
}

test {
    _ = @import("bun-ansi-slice.test.zig");
}
