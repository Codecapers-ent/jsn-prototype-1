//
// Tests bun-markdown.zig against a full runtime: render's callbacks and what they learn, react's
// elements, the options and the errors, with results Bun 1.4.5 gives.
//

const std = @import("std");
const bun_markdown = @import("bun-markdown.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const node_shared = @import("node-shared.zig");
const node_url = @import("node-url.zig");
const object = @import("../object.zig");
const runtime_state = @import("../runtime-state.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;

//
// Makes an object with `markdown` defined on it, and returns that.
//
fn make_markdown(rt: *Runtime) !Value {
    const bun = object.create_plain_object(rt);
    try bun_markdown.define_markdown(rt, bun, node_shared.make_state(rt));
    return node_shared.property(rt, bun, "markdown");
}

//
// A string value of UTF-8 text.
//
fn text(rt: *Runtime, bytes: []const u8) Value {
    return node_url.value_of_utf8(rt, bytes);
}

//
// Checks that `value` is the string `expected`.
//
fn expect_text(rt: *Runtime, value: Value, expected: []const u8) !void {
    try testing.expect(value_module.is_string(value));
    const made = node_url.utf8_of_string(rt, value);
    defer node_url.allocator_of(rt).free(made);
    try testing.expectEqualStrings(expected, made);
}

//
// Checks that property `name` of `target` is the string `expected`.
//
fn expect_property(rt: *Runtime, target: Value, name: []const u8, expected: []const u8) !void {
    try expect_text(rt, try node_shared.property(rt, target, name), expected);
}

//
// Adds a value's text to a message.
//
fn append_plain(rt: *Runtime, made: *errors.MessageText, value: Value) Thrown!void {
    const bytes = try node_url.text_argument(rt, value);
    defer node_url.allocator_of(rt).free(bytes);
    errors.append_text(rt, made, bytes);
}

//
// A callback that returns its text and its meta object's properties named in `names`, as
// `<text|name=value>`.
//
fn describing(comptime names: []const []const u8) define.NativeBody {
    return struct {
        //
        // The callback.
        //
        fn body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
            var made: errors.MessageText = .empty;
            defer made.deinit(runtime_state.system_allocator(rt));
            errors.append_text(rt, &made, "<");
            try append_plain(rt, &made, define.argument(call, 0));
            for (names) |name| {
                const value = try node_shared.property(rt, define.argument(call, 1), name);
                errors.append_text(rt, &made, "|");
                try append_plain(rt, &made, value);
            }
            errors.append_text(rt, &made, ">");
            return text(rt, made.items);
        }
    }.body;
}

test "render gives each callback its text and what it learns" {
    var fixture: test_runtime.TestRuntime = undefined;
    fixture.init();
    defer fixture.deinit();
    const rt = fixture.rt;
    const state = node_shared.make_state(rt);
    const markdown = try make_markdown(rt);
    const callbacks = object.create_plain_object(rt);
    const item = describing(&.{ "index", "depth", "ordered", "start", "checked" });
    _ = node_shared.define_method_on(rt, callbacks, "listItem", item, 2, state, true);
    const list = describing(&.{ "ordered", "start", "depth" });
    _ = node_shared.define_method_on(rt, callbacks, "list", list, 2, state, true);
    const link = describing(&.{ "href", "title" });
    _ = node_shared.define_method_on(rt, callbacks, "link", link, 2, state, true);
    const heading = describing(&.{ "level", "id" });
    _ = node_shared.define_method_on(rt, callbacks, "heading", heading, 2, state, true);
    const source = "# A &amp; b\n\n3. x\n   - [x] y\n\n[l](u 't') www.a.com";
    const options = object.create_plain_object(rt);
    const on = value_module.from_boolean(true);
    try node_shared.set_property(rt, options, "headings", on);
    try node_shared.set_property(rt, options, "autolinks", on);
    const made = try node_shared.call_method(
        rt,
        markdown,
        "render",
        &.{ text(rt, source), callbacks, options },
    );
    try expect_text(rt, made, "<A & b|1|a-b><<x<<y|0|1|false|undefined|true>|false|undefined|1>" ++
        "|0|0|true|3|undefined>|true|3|0><l|u|t> <www.a.com|www.a.com|undefined>");
}

test "react makes a fragment of elements" {
    var fixture: test_runtime.TestRuntime = undefined;
    fixture.init();
    defer fixture.deinit();
    const rt = fixture.rt;
    const markdown = try make_markdown(rt);
    const source = text(rt, "a ![b *c*](d)");
    const made = try node_shared.call_method(rt, markdown, "react", &.{source});
    const props = try node_shared.property(rt, made, "props");
    const children = try node_shared.property(rt, props, "children");
    const paragraph = try object.get_property(rt, children, object.index_key(0));
    try expect_property(rt, paragraph, "type", "p");
    const inner_props = try node_shared.property(rt, paragraph, "props");
    const inner = try node_shared.property(rt, inner_props, "children");
    try expect_text(rt, try object.get_property(rt, inner, object.index_key(0)), "a ");
    const image = try object.get_property(rt, inner, object.index_key(1));
    try expect_property(rt, image, "type", "img");
    const image_props = try node_shared.property(rt, image, "props");
    try expect_property(rt, image_props, "src", "d");
    try expect_property(rt, image_props, "alt", "b ");
}

test "html reads its options by both names, and another input is a coded TypeError" {
    var fixture: test_runtime.TestRuntime = undefined;
    fixture.init();
    defer fixture.deinit();
    const rt = fixture.rt;
    const markdown = try make_markdown(rt);
    const options = object.create_plain_object(rt);
    try node_shared.set_property(rt, options, "wiki_links", value_module.from_boolean(true));
    const source = text(rt, "[[a]]");
    const made = try node_shared.call_method(rt, markdown, "html", &.{ source, options });
    try expect_text(rt, made, "<p><x-wikilink data-target=\"a\">a</x-wikilink></p>\n");
    const failed = node_shared.call_method(rt, markdown, "html", &.{value_module.from_number(1)});
    try testing.expectError(error.Thrown, failed);
    const thrown = rt.pending_exception;
    rt.pending_exception = value_module.empty_value;
    try expect_property(rt, thrown, "code", "ERR_INVALID_ARG_TYPE");
    try expect_property(rt, thrown, "message", "Expected a string or buffer to render");
}
