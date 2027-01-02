//
// Tests bun-inspect-text.zig: the color markup, JSON escapes, the frames of a stack string as Bun
// 1.4.5 prints them, and the layout of a table.
//

const std = @import("std");
const text_module = @import("bun-inspect-text.zig");

const testing = std.testing;
const Text = std.ArrayList(u8);

test "markup gives escapes with colors and nothing without" {
    try testing.expectEqualStrings("\x1b[0m\x1b[36m[x]", text_module.pretty("<r><cyan>[x]", true));
    try testing.expectEqualStrings("[x]", text_module.pretty("<r><cyan>[x]", false));
}

test "JSON strings escape controls in upper case and keep Latin-1 letters" {
    var text: Text = .empty;
    defer text.deinit(testing.allocator);
    try text_module.append_json_latin1(testing.allocator, &text, "\x1b\x0b\n\"\\'\xe9");
    try testing.expectEqualStrings("\"\\u001B\\u000B\\n\\\"\\\\'\u{e9}\"", text.items);
    try testing.expect(text_module.is_latin1_identifier(@as([]const u8, "$a_1")));
    try testing.expect(!text_module.is_latin1_identifier(@as([]const u8, "1a")));
}

test "the frames of a stack string print as Bun prints them" {
    const stack = "Error: m\n    at async foo (a.js:1:2)\n    at new Bar (b.js:3)\n" ++
        "    at <anonymous> (c.js:4:5)\n    at global code (d.js:1:1)\n    at unknown\n" ++
        "    at x.js:1:1";
    var text: Text = .empty;
    defer text.deinit(testing.allocator);
    try text_module.append_stack_trace(testing.allocator, &text, stack, "/", false);
    const expected = "      at foo (a.js:1:2)\n      at new Bar (b.js:3:1)\n" ++
        "      at c.js:4:5\n      at d.js:1:1\n      at unknown:1:1\n";
    try testing.expectEqualStrings(expected, text.items);
    text.clearRetainingCapacity();
    const colored = "\x1b[0m      \x1b[2mat \x1b[0mfoo\x1b[2m (\x1b[0m\x1b[0m\x1b[36ma.js" ++
        "\x1b[0m\x1b[2m:\x1b[0m\x1b[33m1\x1b[0m\x1b[2m:\x1b[33m2\x1b[0m\x1b[2m)\x1b[0m\n";
    try text_module.append_stack_trace(testing.allocator, &text, stack[0..36], "/", true);
    try testing.expectEqualStrings(colored, text.items);
}

test "a table aligns keys right and cells left" {
    const gpa = testing.allocator;
    var table: text_module.Table = .{};
    defer text_module.deinit_table(gpa, &table);
    try table.cell_text.appendSlice(gpa, " a10xy");
    try table.columns.append(gpa, .{ .name = .{ .offset = 0, .length = 1, .width = 1 } });
    const name: text_module.Cell = .{ .offset = 1, .length = 1, .width = 1 };
    try table.columns.append(gpa, .{ .name = name, .width = 2 });
    try table.cells.append(gpa, .{ .offset = 4, .length = 2, .width = 2 });
    const key: text_module.Cell = .{ .offset = 3, .length = 1, .width = 1 };
    try table.rows.append(gpa, .{ .key = key, .first_cell = 0, .cell_count = 1 });
    try table.rows.append(gpa, .{ .key = key, .first_cell = 1, .cell_count = 0 });
    var text: Text = .empty;
    defer text.deinit(gpa);
    try text_module.append_table(gpa, &text, &table, 9, false);
    const expected = "┌───┬────┐\n│   │ a  │\n├───┼────┤\n" ++
        "│ 0 │ xy │\n│ 0 │    │\n└───┴────┘\n";
    try testing.expectEqualStrings(expected, text.items);
}
