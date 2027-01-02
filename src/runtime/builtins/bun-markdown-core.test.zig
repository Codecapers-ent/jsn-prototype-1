//
// Tests bun-markdown-core.zig: HTML against what Bun 1.4.5's Bun.markdown.html gives, heading ids,
// autolinks, and that a renderer's error ends the parse.
//

const std = @import("std");
const core = @import("bun-markdown-core.zig");

const testing = std.testing;

//
// Checks the HTML of `source`.
//
fn expect_html(source: []const u8, options: core.Options, expected: []const u8) !void {
    const made = try core.render_to_html(testing.allocator, source, options);
    defer testing.allocator.free(made);
    try testing.expectEqualStrings(expected, made);
}

test "blocks, tables, task lists and code fences are written as Bun writes them" {
    try expect_html("\xef\xbb\xbf# T & t\n\n> q\n\n---", .{},
        "<h1>T &amp; t</h1>\n<blockquote>\n<p>q</p>\n</blockquote>\n<hr />\n");
    try expect_html("3. a\n4. b\n\n- [x] c\n- [ ] d", .{}, "<ol start=\"3\">\n<li>a</li>\n" ++
        "<li>b</li>\n</ol>\n<ul>\n<li class=\"task-list-item\"><input type=\"checkbox\" " ++
        "class=\"task-list-item-checkbox\" disabled checked>c</li>\n" ++
        "<li class=\"task-list-item\"><input type=\"checkbox\" " ++
        "class=\"task-list-item-checkbox\" disabled>d</li>\n</ul>\n");
    try expect_html("|a|b|\n|:-|-:|\n|1|2|", .{}, "<table>\n<thead>\n<tr><th align=\"left\">a" ++
        "</th><th align=\"right\">b</th></tr>\n</thead>\n<tbody>\n<tr><td align=\"left\">1</td>" ++
        "<td align=\"right\">2</td></tr>\n</tbody>\n</table>\n");
    try expect_html("|a|\n|-|\n|`x\\|y` \\| z|", .{}, "<table>\n<thead>\n<tr><th>a</th></tr>\n" ++
        "</thead>\n<tbody>\n<tr><td><code>x|y</code> | z</td></tr>\n</tbody>\n</table>\n");
    try expect_html("```a&amp;b c\n<q>\n```", .{},
        "<pre><code class=\"language-a&amp;b\">&lt;q&gt;\n</code></pre>\n");
}

test "links, images and autolinks are escaped as Bun escapes them" {
    try expect_html("[x](b'c&apos;\\_ 'ti\\_t&amp;') ![a *b*](c&amp;d \"t\")", .{},
        "<p><a href=\"b&#x27;c&#x27;_\" title=\"ti_t&amp;\">x</a> " ++
        "<img src=\"c&amp;d\" alt=\"a b\" title=\"t\" /></p>\n");
    try expect_html("www.a.com/b me@x.co <http://a.b/\xc3\xa9>", .{ .permissive_autolinks = true },
        "<p><a href=\"http://www.a.com/b\">www.a.com/b</a> <a href=\"mailto:me@x.co\">me@x.co" ++
        "</a> <a href=\"http://a.b/%C3%A9\">http://a.b/\xc3\xa9</a></p>\n");
}

test "headings get GitHub's ids, and disallowed tags are escaped" {
    const both: core.Options = .{ .heading_ids = true, .autolink_headings = true };
    try expect_html("# A *b*!\n# a b", both, "<h1 id=\"a-b\"><a href=\"#a-b\">A <em>b</em>!</a>" ++
        "</h1>\n<h1 id=\"a-b-1\"><a href=\"#a-b-1\">a b</a></h1>\n");
    try expect_html("<script>x</script>\n<scripts>\n", .{ .tag_filter = true },
        "&lt;script>x&lt;/script>\n<scripts>\n");
}

//
// A renderer whose text function throws.
//
const Throwing = struct {
    texts: u32 = 0,

    //
    // Takes every block and span.
    //
    pub fn enter_block(_: *Throwing, _: std.mem.Allocator, _: core.Block) core.RenderError!void {}
    pub fn leave_block(_: *Throwing, _: std.mem.Allocator, _: core.Block) core.RenderError!void {}
    pub fn enter_span(_: *Throwing, _: std.mem.Allocator, _: core.Span) core.RenderError!void {}
    pub fn leave_span(_: *Throwing, _: std.mem.Allocator, _: core.Span) core.RenderError!void {}

    //
    // Counts the texts and throws at each.
    //
    pub fn text(
        self: *Throwing,
        _: std.mem.Allocator,
        _: core.TextType,
        _: []const u8,
    ) core.RenderError!void {
        self.texts += 1;
        return error.Thrown;
    }
};

test "a renderer's error ends the parse" {
    var renderer: Throwing = .{};
    const parsed = core.parse(Throwing, testing.allocator, "a\n\nb", .{}, &renderer);
    try testing.expectError(error.Thrown, parsed);
    try testing.expectEqual(1, renderer.texts);
}
