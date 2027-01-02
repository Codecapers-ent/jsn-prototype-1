//
// The text half of Bun.inspect, which knows nothing of the runtime: the color markup, string
// escapes, identifier check, frame lines of a stack string and table layout of Bun's printer,
// ported from Bun 1.4.5's src/jsc/ConsoleObject.rs (pfmt!, TablePrinter), src/js_printer/lib.rs
// (write_json_string), src/ast/lexer_tables.rs, src/jsc/VirtualMachine.rs (print_stack_trace) and
// src/jsc/bindings/ZigException.cpp (V8StackTraceIterator). bun-inspect.zig reads the values.
//

const std = @import("std");

const Allocator = std.mem.Allocator;
const Text = std.ArrayList(u8);

//
// The most frames of a stack Bun keeps (Holder::FRAME_COUNT).
//
pub const frames_max: u32 = 32;

//
// The spaces on each side of a table cell.
//
pub const cell_padding: u64 = 1;

//
// Gives the text of Bun's color markup, where `<r>` resets and `<cyan>` colors: each tag is its
// escape sequence with colors and nothing without.
//
pub inline fn pretty(comptime markup: []const u8, comptime colors: bool) []const u8 {
    return comptime blk: {
        @setEvalBranchQuota(20000);
        var result: []const u8 = "";
        var index: usize = 0;
        while (index < markup.len) {
            if (markup[index] != '<') {
                result = result ++ markup[index .. index + 1];
                index += 1;
                continue;
            }
            const end = std.mem.indexOfScalarPos(u8, markup, index, '>').?;
            if (colors) {
                result = result ++ escape_of_tag(markup[index + 1 .. end]);
            }
            index = end + 1;
        }
        break :blk result;
    };
}

//
// Gives the escape sequence of one markup tag.
//
pub fn escape_of_tag(comptime tag: []const u8) []const u8 {
    const tags = .{
        .{ "r", "\x1b[0m" },
        .{ "b", "\x1b[1m" },
        .{ "d", "\x1b[2m" },
        .{ "red", "\x1b[31m" },
        .{ "green", "\x1b[32m" },
        .{ "yellow", "\x1b[33m" },
        .{ "blue", "\x1b[34m" },
        .{ "magenta", "\x1b[35m" },
        .{ "cyan", "\x1b[36m" },
    };
    for (tags) |pair| {
        if (std.mem.eql(u8, pair[0], tag)) {
            return pair[1];
        }
    }
    @compileError("unknown color tag " ++ tag);
}

//
// Returns whether a property name prints without quotes: a letter, `$` or `_`, then those and
// digits (is_latin1_identifier). `units` is a slice of bytes or of UTF-16 units.
//
pub fn is_latin1_identifier(units: anytype) bool {
    if (units.len == 0) {
        return false;
    }
    for (units, 0..) |unit, index| {
        const known = switch (unit) {
            'a'...'z', 'A'...'Z', '$', '_' => true,
            '0'...'9' => index > 0,
            else => false,
        };
        if (!known) {
            return false;
        }
    }
    return true;
}

//
// Appends code points, each below U+10000, as a JSON string in double quotes (write_json_string
// with the Latin-1 encoding).
//
pub fn append_json_latin1(gpa: Allocator, text: *Text, bytes: []const u8) Allocator.Error!void {
    try text.append(gpa, '"');
    for (bytes) |byte| {
        try append_json_point(gpa, text, byte);
    }
    try text.append(gpa, '"');
}

//
// Appends valid UTF-8 as a JSON string in double quotes (write_json_string with the UTF-8
// encoding).
//
pub fn append_json_utf8(gpa: Allocator, text: *Text, bytes: []const u8) Allocator.Error!void {
    try text.append(gpa, '"');
    var iterator = std.unicode.Utf8View.initUnchecked(bytes).iterator();
    while (iterator.nextCodepoint()) |point| {
        try append_json_point(gpa, text, point);
    }
    try text.append(gpa, '"');
}

//
// Appends one code point as write_pre_quoted_string writes it for JSON in double quotes.
//
pub fn append_json_point(gpa: Allocator, text: *Text, point: u21) Allocator.Error!void {
    switch (point) {
        0x08 => try text.appendSlice(gpa, "\\b"),
        0x0C => try text.appendSlice(gpa, "\\f"),
        0x0A => try text.appendSlice(gpa, "\\n"),
        0x0D => try text.appendSlice(gpa, "\\r"),
        0x09 => try text.appendSlice(gpa, "\\t"),
        '\\' => try text.appendSlice(gpa, "\\\\"),
        '"' => try text.appendSlice(gpa, "\\\""),
        0...0x07, 0x0B, 0x0E...0x1F, 0xFEFF, 0x2028, 0x2029 => {
            var buffer: [6]u8 = undefined;
            const escape = std.fmt.bufPrint(&buffer, "\\u{X:0>4}", .{point}) catch unreachable;
            try text.appendSlice(gpa, escape);
        },
        else => {
            var buffer: [4]u8 = undefined;
            const length = std.unicode.utf8Encode(point, &buffer) catch unreachable;
            try text.appendSlice(gpa, buffer[0..length]);
        },
    }
}

//
// What a frame of a stack string ran: an ordinary function, a constructor or the top level.
//
pub const FrameCode = enum {
    none,
    constructor,
    global,
};

//
// One frame read from a stack string. The slices point into the stack.
//
pub const Frame = struct {
    function_name: []const u8 = "",
    source_url: []const u8 = "",
    line: u32 = 1,
    column: u32 = 1,
    code: FrameCode = .none,
};

//
// Reads the next frame of a stack string from `offset` on, which it moves past the frame, or
// gives null at the end or at a line that is no frame (V8StackTraceIterator::parseFrame).
//
pub fn parse_frame(stack: []const u8, offset: *usize) ?Frame {
    if (offset.* >= stack.len) {
        return null;
    }
    const marker = "\n    at ";
    const found = std.mem.indexOfPos(u8, stack, offset.*, marker) orelse {
        offset.* = stack.len;
        return null;
    };
    const start = found + marker.len;
    const end = std.mem.indexOfScalarPos(u8, stack, start, '\n') orelse stack.len;
    if (start >= end) {
        return null;
    }
    const line = stack[start..end];
    offset.* = end;
    const opening = std.mem.lastIndexOfScalar(u8, line, '(');
    const closing = std.mem.lastIndexOfScalar(u8, line, ')');
    if (opening == null or closing == null or opening.? > closing.?) {
        if (std.mem.eql(u8, line, "unknown")) {
            return .{ .source_url = line };
        }
        offset.* = stack.len;
        return null;
    }
    var frame: Frame = .{};
    read_location(line[opening.? + 1 .. closing.?], &frame);
    var name = line[0 .. opening.? -| 1];
    if (std.mem.eql(u8, name, "global code")) {
        name = "";
        frame.code = .global;
    }
    if (std.mem.startsWith(u8, name, "async ")) {
        name = name["async ".len..];
    }
    if (std.mem.startsWith(u8, name, "new ")) {
        frame.code = .constructor;
        name = name["new ".len..];
    }
    if (std.mem.eql(u8, name, "<anonymous>")) {
        name = "";
    }
    frame.function_name = name;
    return frame;
}

//
// Reads the text between a frame's parentheses, `file`, `file:line` or `file:line:column`, where
// the file may hold colons itself.
//
pub fn read_location(inner: []const u8, frame: *Frame) void {
    frame.source_url = inner;
    const last = std.mem.lastIndexOfScalar(u8, inner, ':') orelse return;
    const last_number = leading_integer(inner[last + 1 ..]);
    const before = std.mem.lastIndexOfScalar(u8, inner[0..last], ':') orelse {
        if (last_number) |line| {
            frame.source_url = inner[0..last];
            frame.line = line;
        }
        return;
    };
    if (leading_integer(inner[before + 1 .. last])) |line| {
        frame.source_url = inner[0..before];
        frame.line = line;
        if (last_number) |column| {
            frame.column = column;
        }
        return;
    }
    if (last_number) |line| {
        frame.source_url = inner[0..last];
        frame.line = line;
    }
}

//
// Reads the decimal integer a text starts with, after spaces, and ignores what follows
// (WTF::parseIntegerAllowingTrailingJunk), or gives null without one.
//
pub fn leading_integer(text: []const u8) ?u32 {
    const trimmed = std.mem.trimStart(u8, text, " \t");
    var length: usize = 0;
    while (length < trimmed.len and std.ascii.isDigit(trimmed[length])) {
        length += 1;
    }
    return std.fmt.parseInt(u32, trimmed[0..length], 10) catch null;
}

//
// Appends the frames of a stack string as print_stack_trace prints them. `root` is the working
// directory, which colors dim at the start of a file's path.
//
pub fn append_stack_trace(
    gpa: Allocator,
    text: *Text,
    stack: []const u8,
    root: []const u8,
    comptime colors: bool,
) Allocator.Error!void {
    var offset: usize = 0;
    for (0..frames_max) |_| {
        const frame = parse_frame(stack, &offset) orelse return;
        if (frame.source_url.len == 0 and frame.function_name.len == 0) {
            continue;
        }
        const has_name = frame.code == .constructor or
            (frame.code == .none and frame.function_name.len > 0);
        try text.appendSlice(gpa, pretty("<r>      <d>at <r>", colors));
        if (has_name) {
            if (frame.code == .constructor) {
                try text.appendSlice(gpa, "new ");
            }
            try text.appendSlice(gpa, frame.function_name);
            try text.appendSlice(gpa, pretty("<d> (<r>", colors));
        }
        try append_location(gpa, text, &frame, root, colors);
        if (has_name) {
            try text.appendSlice(gpa, pretty("<d>)<r>", colors));
        }
        try text.append(gpa, '\n');
    }
}

//
// Appends a frame's file, line and column (SourceURLFormatter for a remapped frame, which one
// read from a string is).
//
pub fn append_location(
    gpa: Allocator,
    text: *Text,
    frame: *const Frame,
    root: []const u8,
    comptime colors: bool,
) Allocator.Error!void {
    const url = frame.source_url;
    try text.appendSlice(gpa, pretty("<r><cyan>", colors));
    if (colors and root.len > 1 and std.mem.startsWith(u8, url, root)) {
        try text.appendSlice(gpa, pretty("<d>", colors));
        try text.appendSlice(gpa, std.mem.trimEnd(u8, root, "/"));
        try text.append(gpa, '/');
        try text.appendSlice(gpa, pretty("<r><cyan>", colors));
        try text.appendSlice(gpa, std.mem.trimStart(u8, url[root.len..], "/"));
    } else {
        try text.appendSlice(gpa, url);
    }
    if (url.len > 0) {
        try text.appendSlice(gpa, pretty("<r><d>:", colors));
    }
    try text.appendSlice(gpa, pretty("<r><yellow>", colors));
    try text.print(gpa, "{d}", .{frame.line});
    try text.appendSlice(gpa, pretty("<r><d>:<yellow>", colors));
    try text.print(gpa, "{d}", .{frame.column});
    try text.appendSlice(gpa, pretty("<r>", colors));
}

//
// A piece of the text all cells of a table are in, and the terminal columns it takes.
//
pub const Cell = struct {
    offset: usize,
    length: usize,
    width: u64,
};

//
// A table's column: the cell of its name and its width.
//
pub const Column = struct {
    name: Cell,
    width: u64 = 1,
};

//
// A table's row: the cell of its key, where its cells begin in the table's list of cells and how
// many it has, and its cell in the Values column.
//
pub const Row = struct {
    key: Cell,
    first_cell: usize,
    cell_count: usize,
    values_cell: ?Cell = null,
};

//
// The collected columns and rows of a table, with the text of every cell.
//
pub const Table = struct {
    cell_text: Text = .empty,
    columns: std.ArrayList(Column) = .empty,
    rows: std.ArrayList(Row) = .empty,
    cells: std.ArrayList(?Cell) = .empty,

    //
    // The width of the Values column, or null when no row has a cell in it.
    //
    values_width: ?u64 = null,
};

//
// Frees a table's lists.
//
pub fn deinit_table(gpa: Allocator, table: *Table) void {
    table.cell_text.deinit(gpa);
    table.columns.deinit(gpa);
    table.rows.deinit(gpa);
    table.cells.deinit(gpa);
}

//
// Appends one horizontal line of a table between its corners.
//
pub fn append_rule(
    gpa: Allocator,
    text: *Text,
    table: *const Table,
    left: []const u8,
    middle: []const u8,
    right: []const u8,
) Allocator.Error!void {
    try text.appendSlice(gpa, left);
    for (table.columns.items, 0..) |column, index| {
        if (index > 0) {
            try text.appendSlice(gpa, middle);
        }
        for (0..column.width + cell_padding * 2) |_| {
            try text.appendSlice(gpa, "─");
        }
    }
    try text.appendSlice(gpa, right);
}

//
// Appends a collected table (print_table after its rows are collected). `values_column` is the
// index of the Values column, past the last column when there is none.
//
pub fn append_table(
    gpa: Allocator,
    text: *Text,
    table: *Table,
    values_column: usize,
    comptime colors: bool,
) Allocator.Error!void {
    for (table.columns.items) |*column| {
        column.width = @max(column.width, column.name.width);
    }
    try append_rule(gpa, text, table, "┌", "┬", "┐\n");
    for (table.columns.items) |column| {
        try text.appendSlice(gpa, "│ ");
        try text.appendSlice(gpa, pretty("<r><b>", colors));
        try text.appendSlice(gpa, text_of(table, column.name));
        try text.appendSlice(gpa, pretty("<r>", colors));
        try text.appendNTimes(gpa, ' ', column.width - column.name.width + cell_padding);
    }
    try text.appendSlice(gpa, "│\n");
    try append_rule(gpa, text, table, "├", "┼", "┤\n");
    for (table.rows.items) |*row| {
        try append_row(gpa, text, table, row, values_column);
    }
    try append_rule(gpa, text, table, "└", "┴", "┘\n");
}

//
// Appends one row: its key aligned right, then its cells aligned left (print_row).
//
pub fn append_row(
    gpa: Allocator,
    text: *Text,
    table: *const Table,
    row: *const Row,
    values_column: usize,
) Allocator.Error!void {
    const key_padding = table.columns.items[0].width -| row.key.width + cell_padding;
    try text.appendSlice(gpa, "│");
    try text.appendNTimes(gpa, ' ', key_padding);
    try text.appendSlice(gpa, text_of(table, row.key));
    try text.appendNTimes(gpa, ' ', cell_padding);
    for (table.columns.items[1..], 0..) |column, index| {
        try text.appendSlice(gpa, "│");
        var found: ?Cell = null;
        if (index + 1 == values_column) {
            found = row.values_cell;
        } else if (index < row.cell_count) {
            found = table.cells.items[row.first_cell + index];
        }
        const cell = found orelse {
            try text.appendNTimes(gpa, ' ', column.width + cell_padding * 2);
            continue;
        };
        try text.appendNTimes(gpa, ' ', cell_padding);
        try text.appendSlice(gpa, text_of(table, cell));
        try text.appendNTimes(gpa, ' ', column.width -| cell.width + cell_padding);
    }
    try text.appendSlice(gpa, "│\n");
}

//
// Returns the text of a cell.
//
pub fn text_of(table: *const Table, cell: Cell) []const u8 {
    return table.cell_text.items[cell.offset..][0..cell.length];
}

test {
    _ = @import("bun-inspect-text.test.zig");
}
