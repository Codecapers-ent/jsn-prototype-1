//
// Makes Bun.markdown's html, render, react and ansi functions: it reads their arguments and
// options and makes JavaScript's values of what the parser in bun-markdown-core.zig finds, as
// Bun's src/runtime/api/MarkdownObject.rs does. docs/bun-markdown.md explains it.
//

const std = @import("std");
const ansi = @import("bun-markdown-ansi.zig");
const array = @import("../array.zig");
const console = @import("console.zig");
const conversions = @import("../conversions.zig");
const core = @import("bun-markdown-core.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const node_buffer = @import("node-buffer.zig");
const node_modules = @import("node-modules.zig");
const node_shared = @import("node-shared.zig");
const node_url = @import("node-url.zig");
const object = @import("../object.zig");
const object_layout = @import("../object-layout.zig");
const platform_module = @import("../platform.zig");
const runtime_state = @import("../runtime-state.zig");
const stack_limit = @import("../stack-limit.zig");
const symbol = @import("symbol.zig");
const value_module = @import("../value.zig");

const Allocator = std.mem.Allocator;
const ArrayList = std.ArrayList;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const undefined_value = value_module.undefined_value;

//
// Defines `markdown` on the Bun object.
//
pub fn define_markdown(rt: *Runtime, bun: Value, state: Value) Thrown!void {
    const markdown = object.create_plain_object(rt);
    _ = node_shared.define_method_on(rt, markdown, "html", html_body, 1, state, true);
    _ = node_shared.define_method_on(rt, markdown, "ansi", ansi_body, 2, state, true);
    _ = node_shared.define_method_on(rt, markdown, "render", render_body, 3, state, true);
    _ = node_shared.define_method_on(rt, markdown, "react", react_body, 3, state, true);
    node_modules.define_enumerable(rt, bun, "markdown", markdown);
}

//
// Throws a coded error with a message.
//
pub fn throw_coded(
    rt: *Runtime,
    kind: errors.ErrorKind,
    code: []const u8,
    text: []const u8,
) Thrown {
    var message: errors.MessageText = .empty;
    defer message.deinit(runtime_state.system_allocator(rt));
    errors.append_text(rt, &message, text);
    return console.throw_coded(rt, kind, code, &message);
}

//
// The UTF-8 text of the first argument, a string, a String object, an ArrayBuffer or a view of
// one. Bun pins a buffer's memory for the call; here its bytes are copied, so a callback can't
// change them under the parse. Owned by the caller.
//
pub fn read_input(rt: *Runtime, value: Value) Thrown![]u8 {
    if (value_module.is_string(value)) {
        return node_url.utf8_of_string(rt, value);
    }
    if (value_module.is_object(value)) {
        switch (object_layout.class_of(value)) {
            .string_wrapper => return node_url.text_argument(rt, value),
            .typed_array, .data_view, .array_buffer => {
                const bytes = try node_buffer.bytes_argument(rt, value);
                const gpa = node_url.allocator_of(rt);
                return gpa.dupe(u8, bytes) catch node_url.out_of_memory(rt);
            },
            else => {},
        }
    }
    const message = "Expected a string or buffer to render";
    return throw_coded(rt, .type_error, "ERR_INVALID_ARG_TYPE", message);
}

//
// Throws what a parse of `length` bytes ended with (parser_err_to_js).
//
pub fn throw_parse_error(rt: *Runtime, failure: core.ParseError, length: usize) Thrown {
    switch (failure) {
        error.Thrown => return error.Thrown,
        error.OutOfMemory => node_url.out_of_memory(rt),
        error.InputTooLarge => {
            var bytes: [160]u8 = undefined;
            const text = std.fmt.bufPrint(&bytes, "The value of \"input.byteLength\" is out of " ++
                "range. It must be <= {d}. Received {d}", .{ core.max_input_length, length }) catch
                unreachable;
            return throw_coded(rt, .range_error, "ERR_OUT_OF_RANGE", text);
        },
    }
}

//
// Sets `field` to the truth of property `name` of `source` unless it is undefined
// (get_boolean_loose). Returns whether it was set.
//
pub fn read_boolean(rt: *Runtime, source: Value, name: []const u8, field: *bool) Thrown!bool {
    const value = try node_shared.property(rt, source, name);
    if (value == undefined_value) {
        return false;
    }
    field.* = conversions.to_boolean(value);
    return true;
}

//
// The options that are a boolean of the options object itself, in the order Bun reads them: the
// field's name, which is a name of the property too, and the property's camelCase name.
//
pub const boolean_options = [_]struct { field: []const u8, camel: []const u8 }{
    .{ .field = "tables", .camel = "tables" },
    .{ .field = "strikethrough", .camel = "strikethrough" },
    .{ .field = "tasklists", .camel = "tasklists" },
    .{ .field = "hard_soft_breaks", .camel = "hardSoftBreaks" },
    .{ .field = "wiki_links", .camel = "wikiLinks" },
    .{ .field = "underline", .camel = "underline" },
    .{ .field = "latex_math", .camel = "latexMath" },
    .{ .field = "collapse_whitespace", .camel = "collapseWhitespace" },
    .{ .field = "permissive_atx_headers", .camel = "permissiveAtxHeaders" },
    .{ .field = "no_indented_code_blocks", .camel = "noIndentedCodeBlocks" },
    .{ .field = "no_html_blocks", .camel = "noHtmlBlocks" },
    .{ .field = "no_html_spans", .camel = "noHtmlSpans" },
    .{ .field = "tag_filter", .camel = "tagFilter" },
};

//
// The parser's options from the options argument (parse_options).
//
pub fn parse_options(rt: *Runtime, given: Value) Thrown!core.Options {
    var options: core.Options = .{};
    if (!value_module.is_object(given)) {
        return options;
    }
    const autolinks = try node_shared.property(rt, given, "autolinks");
    if (value_module.is_boolean(autolinks)) {
        options.permissive_autolinks = conversions.to_boolean(autolinks);
    } else if (value_module.is_object(autolinks)) {
        _ = try read_boolean(rt, autolinks, "url", &options.permissive_url_autolinks);
        _ = try read_boolean(rt, autolinks, "www", &options.permissive_www_autolinks);
        _ = try read_boolean(rt, autolinks, "email", &options.permissive_email_autolinks);
    }
    const headings = try node_shared.property(rt, given, "headings");
    if (value_module.is_boolean(headings)) {
        options.heading_ids = conversions.to_boolean(headings);
        options.autolink_headings = options.heading_ids;
    } else if (value_module.is_object(headings)) {
        _ = try read_boolean(rt, headings, "ids", &options.heading_ids);
        _ = try read_boolean(rt, headings, "autolink", &options.autolink_headings);
    }
    inline for (boolean_options) |option| {
        const field = &@field(options, option.field);
        const found = try read_boolean(rt, given, option.camel, field);
        if (!found and !comptime std.mem.eql(u8, option.camel, option.field)) {
            _ = try read_boolean(rt, given, option.field, field);
        }
    }
    return options;
}

//
// Bun.markdown.html(text, options) (render_to_html).
//
pub fn html_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const gpa = node_url.allocator_of(rt);
    const input = try read_input(rt, argument(call, 0));
    defer gpa.free(input);
    const options = try parse_options(rt, argument(call, 1));
    const made = core.render_to_html(gpa, input, options) catch |failure| {
        return throw_parse_error(rt, failure, input.len);
    };
    defer gpa.free(made);
    return node_url.value_of_utf8(rt, made);
}

//
// Bun.markdown.ansi(text, theme) (render_to_ansi). A terminal whose COLORFGBG tells of a light
// background gets its colors unless the theme says otherwise.
//
pub fn ansi_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const gpa = node_url.allocator_of(rt);
    const input = try read_input(rt, argument(call, 0));
    defer gpa.free(input);
    var theme: ansi.Theme = .{};
    var bytes: [64]u8 = undefined;
    if (platform_module.environment_variable(&rt.platform, "COLORFGBG", &bytes)) |value| {
        theme.light = ansi.is_light(value);
    }
    const given = argument(call, 1);
    if (value_module.is_object(given)) {
        _ = try read_boolean(rt, given, "colors", &theme.colors);
        _ = try read_boolean(rt, given, "hyperlinks", &theme.hyperlinks);
        _ = try read_boolean(rt, given, "kittyGraphics", &theme.kitty_graphics);
        _ = try read_boolean(rt, given, "light", &theme.light);
        const columns = try node_shared.property(rt, given, "columns");
        if (value_module.is_number(columns)) {
            const count = try conversions.to_int32(rt, columns);
            theme.columns = @intCast(std.math.clamp(count, 0, std.math.maxInt(u16)));
        }
    }
    const made = ansi.render_to_ansi(gpa, input, theme) catch |failure| {
        return throw_parse_error(rt, failure, input.len);
    };
    defer gpa.free(made);
    return node_url.value_of_utf8(rt, made);
}

//
// Bun.markdown.render(text, callbacks, options) (render).
//
pub fn render_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const gpa = node_url.allocator_of(rt);
    const input = try read_input(rt, argument(call, 0));
    defer gpa.free(input);
    const options = try parse_options(rt, argument(call, 2));
    var renderer: CallbackRenderer = .{
        .rt = rt,
        .tracker = .{ .enabled = options.heading_ids },
    };
    defer renderer.deinit(gpa);
    renderer.stack.append(gpa, .{ .collects = true }) catch node_url.out_of_memory(rt);
    try renderer.read_callbacks(argument(call, 1));
    core.parse(CallbackRenderer, gpa, input, options, &renderer) catch |failure| {
        return throw_parse_error(rt, failure, input.len);
    };
    return node_url.value_of_utf8(rt, renderer.stack.items[0].buffer.items);
}

//
// Bun.markdown.react(text, components, options) (render_react): a React fragment whose children
// are the document's blocks. It reads reactVersion before the other arguments, as Bun does.
//
pub fn react_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const gpa = node_url.allocator_of(rt);
    const given = argument(call, 2);
    var kind: []const u8 = "react.transitional.element";
    if (value_module.is_object(given)) {
        const version = try node_shared.property(rt, given, "reactVersion");
        if (value_module.is_number(version) and try conversions.to_int32(rt, version) <= 18) {
            kind = "react.element";
        }
    }
    const input = try read_input(rt, argument(call, 0));
    defer gpa.free(input);
    const options = try parse_options(rt, given);
    var renderer: ReactRenderer = .{
        .rt = rt,
        .tracker = .{ .enabled = options.heading_ids },
        .kind = registered_symbol(rt, kind),
        .kept = node_shared.make_array(rt),
    };
    defer renderer.deinit(gpa);
    const children = node_shared.make_array(rt);
    array.append(rt, renderer.kept, children);
    renderer.stack.append(gpa, .{ .children = children }) catch node_url.out_of_memory(rt);
    try renderer.read_components(argument(call, 1));
    core.parse(ReactRenderer, gpa, input, options, &renderer) catch |failure| {
        return throw_parse_error(rt, failure, input.len);
    };
    const props = object.create_plain_object(rt);
    node_modules.define_enumerable(rt, props, "children", children);
    return renderer.create_element(registered_symbol(rt, "react.fragment"), props);
}

//
// The symbol Symbol.for gives for `key`.
//
pub fn registered_symbol(rt: *Runtime, key: []const u8) Value {
    return symbol.registered_symbol(rt, node_shared.text_value(rt, key));
}

//
// Throws a RangeError when the native stack is nearly used up, as Bun's renderers check at each
// of the parser's calls.
//
pub fn check_stack(rt: *Runtime) Thrown!void {
    if (stack_limit.is_exhausted(rt, @frameAddress())) {
        return stack_limit.throw_stack_overflow(rt);
    }
}

//
// The address of a link as it was written, without what the parser put before an autolink's.
//
pub fn written_href(span: core.Span) []const u8 {
    return core.text_of(span.href)[span.added..];
}

//
// Defines property `name` of `target` as the string of UTF-8 `text`.
//
pub fn put_text(rt: *Runtime, target: Value, name: []const u8, text: []const u8) void {
    node_modules.define_enumerable(rt, target, name, node_url.value_of_utf8(rt, text));
}

//
// The name of a cell's alignment as a string, or undefined for the default one.
//
pub fn alignment_value(rt: *Runtime, data: u32) Value {
    const name = core.alignment_name(data) orelse return undefined_value;
    return node_shared.text_value(rt, name);
}

//
// A callback of render's second argument, named as its property there.
//
pub const Callback = enum {
    heading,
    paragraph,
    blockquote,
    code,
    list,
    listItem,
    hr,
    table,
    thead,
    tbody,
    tr,
    th,
    td,
    html,
    strong,
    emphasis,
    link,
    image,
    codespan,
    strikethrough,
    text,
};

//
// A block or span that is open in a CallbackRenderer. Only one with a callback collects the text
// inside it. `child_index` is a list's number of items so far, and an item's place in its list.
//
pub const CallbackEntry = struct {
    buffer: ArrayList(u8) = .empty,
    collects: bool,
    kind: core.BlockType = .doc,
    data: u32 = 0,
    child_index: u32 = 0,
};

//
// Calls a program's function for each element of a document (JsCallbackRenderer). It lives on the
// native stack, where the collector finds the callbacks.
//
pub const CallbackRenderer = struct {
    rt: *Runtime,
    callbacks: std.EnumArray(Callback, Value) = .initFill(undefined_value),
    stack: ArrayList(CallbackEntry) = .empty,
    // The places in `stack` of the entries that collect text, the innermost last, after the
    // first entry, which always does.
    collecting: ArrayList(usize) = .empty,
    list_depth: u32 = 0,
    tracker: core.HeadingIdTracker,

    //
    // Frees the stack with its buffers and the tracker.
    //
    pub fn deinit(self: *CallbackRenderer, gpa: Allocator) void {
        for (self.stack.items) |*entry| {
            entry.buffer.deinit(gpa);
        }
        self.stack.deinit(gpa);
        self.collecting.deinit(gpa);
        self.tracker.deinit(gpa);
    }

    //
    // Reads the functions among the callbacks (extract_callbacks).
    //
    pub fn read_callbacks(self: *CallbackRenderer, given: Value) Thrown!void {
        if (!value_module.is_object(given)) {
            return;
        }
        for (std.enums.values(Callback)) |callback| {
            const value = try node_shared.property(self.rt, given, @tagName(callback));
            if (object.is_callable(value)) {
                self.callbacks.set(callback, value);
            }
        }
    }

    //
    // Opens a block or a span (push_entry).
    //
    pub fn push_entry(
        self: *CallbackRenderer,
        gpa: Allocator,
        entry: CallbackEntry,
    ) core.RenderError!void {
        if (entry.collects) {
            try self.collecting.append(gpa, self.stack.items.len);
        }
        if (entry.kind == .ul or entry.kind == .ol) {
            self.list_depth += 1;
        }
        try self.stack.append(gpa, entry);
    }

    //
    // Closes the innermost block or span, never the document, and returns it, or null
    // (pop_entry). The caller frees its buffer.
    //
    pub fn pop_entry(self: *CallbackRenderer) ?CallbackEntry {
        if (self.stack.items.len <= 1) {
            return null;
        }
        const entry = self.stack.pop().?;
        if (entry.collects) {
            _ = self.collecting.pop();
        }
        if (entry.kind == .ul or entry.kind == .ol) {
            self.list_depth -= 1;
        }
        return entry;
    }

    //
    // Adds text to the innermost entry that collects it (append_output).
    //
    pub fn append_output(
        self: *CallbackRenderer,
        gpa: Allocator,
        text_added: []const u8,
    ) core.RenderError!void {
        const index = self.collecting.getLastOrNull() orelse 0;
        try self.stack.items[index].buffer.appendSlice(gpa, text_added);
    }

    //
    // Closes the innermost entry, and when it has a callback calls it with the text inside and
    // `meta`, unless that is undefined, and adds the text it returns (pop_and_callback).
    //
    pub fn pop_and_call(
        self: *CallbackRenderer,
        gpa: Allocator,
        callback: Value,
        meta: Value,
    ) core.RenderError!void {
        var entry = self.pop_entry() orelse return;
        defer entry.buffer.deinit(gpa);
        if (callback == undefined_value) {
            return;
        }
        const arguments = [_]Value{ node_url.value_of_utf8(self.rt, entry.buffer.items), meta };
        var count: usize = 2;
        if (meta == undefined_value) {
            count = 1;
        }
        try self.call_and_append(gpa, callback, arguments[0..count]);
    }

    //
    // Calls a callback and adds the text it returns, or nothing for undefined or null.
    //
    pub fn call_and_append(
        self: *CallbackRenderer,
        gpa: Allocator,
        callback: Value,
        arguments: []const Value,
    ) core.RenderError!void {
        const result = try function.call(self.rt, callback, undefined_value, arguments);
        if (value_module.is_nullish(result)) {
            return;
        }
        const made = try node_url.text_argument(self.rt, result);
        defer gpa.free(made);
        try self.append_output(gpa, made);
    }

    //
    // The callback for a block, or undefined (get_block_callback).
    //
    pub fn block_callback(self: *const CallbackRenderer, kind: core.BlockType) Value {
        const callback: Callback = switch (kind) {
            .doc => return undefined_value,
            .h => .heading,
            .p => .paragraph,
            .quote => .blockquote,
            .code => .code,
            .ul, .ol => .list,
            .li => .listItem,
            .hr => .hr,
            .table => .table,
            .thead => .thead,
            .tbody => .tbody,
            .tr => .tr,
            .th => .th,
            .td => .td,
            .html => .html,
        };
        return self.callbacks.get(callback);
    }

    //
    // The callback for a span, or undefined (get_span_callback).
    //
    pub fn span_callback(self: *const CallbackRenderer, kind: core.SpanType) Value {
        const callback: Callback = switch (kind) {
            .em => .emphasis,
            .strong => .strong,
            .a => .link,
            .img => .image,
            .code => .codespan,
            .del => .strikethrough,
            .latexmath, .latexmath_display, .wikilink, .u => return undefined_value,
        };
        return self.callbacks.get(callback);
    }

    //
    // Opens a block (enter_block_impl).
    //
    pub fn enter_block(
        self: *CallbackRenderer,
        gpa: Allocator,
        block: core.Block,
    ) core.RenderError!void {
        try check_stack(self.rt);
        if (block.kind == .doc) {
            return;
        }
        if (block.kind == .h) {
            self.tracker.enter_heading();
        }
        var child_index: u32 = 0;
        if (block.kind == .li) {
            const parent = &self.stack.items[self.stack.items.len - 1];
            child_index = parent.child_index;
            parent.child_index += 1;
        }
        try self.push_entry(gpa, .{
            .collects = self.block_callback(block.kind) != undefined_value,
            .kind = block.kind,
            .data = block.data,
            .child_index = child_index,
        });
    }

    //
    // Closes a block and calls its callback (leave_block_impl).
    //
    pub fn leave_block(
        self: *CallbackRenderer,
        gpa: Allocator,
        ended: core.Block,
    ) core.RenderError!void {
        try check_stack(self.rt);
        if (ended.kind == .doc) {
            return;
        }
        var block = ended;
        block.data = self.stack.items[self.stack.items.len - 1].data;
        const callback = self.block_callback(block.kind);
        var meta: Value = undefined_value;
        if (callback != undefined_value) {
            meta = try self.create_block_meta(gpa, block);
        } else if (block.kind == .h) {
            _ = try self.tracker.leave_heading(gpa);
        }
        try self.pop_and_call(gpa, callback, meta);
        if (block.kind == .h) {
            self.tracker.clear_after_heading();
        }
    }

    //
    // Opens a span (enter_span_impl).
    //
    pub fn enter_span(
        self: *CallbackRenderer,
        gpa: Allocator,
        span: core.Span,
    ) core.RenderError!void {
        try check_stack(self.rt);
        const collects = self.span_callback(span.kind) != undefined_value;
        try self.push_entry(gpa, .{ .collects = collects });
    }

    //
    // Closes a span and calls its callback (leave_span_impl).
    //
    pub fn leave_span(
        self: *CallbackRenderer,
        gpa: Allocator,
        span: core.Span,
    ) core.RenderError!void {
        try check_stack(self.rt);
        const callback = self.span_callback(span.kind);
        var meta: Value = undefined_value;
        if (callback != undefined_value) {
            meta = self.create_span_meta(span);
        }
        try self.pop_and_call(gpa, callback, meta);
    }

    //
    // Adds a text, through the text callback when there is one, which never sees a line break or
    // a null character (text_impl).
    //
    pub fn text(
        self: *CallbackRenderer,
        gpa: Allocator,
        kind: core.TextType,
        content: []const u8,
    ) core.RenderError!void {
        try check_stack(self.rt);
        try self.tracker.track_text(gpa, kind, content);
        var bytes: [8]u8 = undefined;
        var shown = content;
        switch (kind) {
            .null_char => return self.append_output(gpa, "\xef\xbf\xbd"),
            .br, .softbr => return self.append_output(gpa, "\n"),
            .entity => shown = core.decode_entity(content, &bytes) orelse content,
            else => {},
        }
        const callback = self.callbacks.get(.text);
        if (callback == undefined_value) {
            return self.append_output(gpa, shown);
        }
        const arguments = [_]Value{node_url.value_of_utf8(self.rt, shown)};
        try self.call_and_append(gpa, callback, &arguments);
    }

    //
    // What the callback of a block learns of it, or undefined (create_block_meta).
    //
    pub fn create_block_meta(
        self: *CallbackRenderer,
        gpa: Allocator,
        block: core.Block,
    ) core.RenderError!Value {
        const rt = self.rt;
        switch (block.kind) {
            .h => {
                const meta = object.create_plain_object(rt);
                const slug = try self.tracker.leave_heading(gpa);
                put_number(rt, meta, "level", block.data);
                if (slug) |id| {
                    put_text(rt, meta, "id", id);
                }
                return meta;
            },
            .ol, .ul => {
                const meta = object.create_plain_object(rt);
                const ordered = block.kind == .ol;
                const ordered_value = value_module.from_boolean(ordered);
                node_modules.define_enumerable(rt, meta, "ordered", ordered_value);
                put_start(rt, meta, ordered, block.data);
                put_number(rt, meta, "depth", self.list_depth -| 1);
                return meta;
            },
            .code => {
                if (block.language.size == 0) {
                    return undefined_value;
                }
                const meta = object.create_plain_object(rt);
                put_text(rt, meta, "language", core.text_of(block.language));
                return meta;
            },
            .th, .td => {
                const meta = object.create_plain_object(rt);
                const alignment = alignment_value(rt, block.data);
                node_modules.define_enumerable(rt, meta, "align", alignment);
                return meta;
            },
            .li => return self.create_item_meta(block),
            else => return undefined_value,
        }
    }

    //
    // What listItem learns of an item: its place in the list, the list's depth, kind and start,
    // and whether a task is checked.
    //
    pub fn create_item_meta(self: *CallbackRenderer, block: core.Block) Value {
        const rt = self.rt;
        const items = self.stack.items;
        const list = items[items.len - 2];
        const ordered = list.kind == .ol;
        const meta = object.create_plain_object(rt);
        put_number(rt, meta, "index", items[items.len - 1].child_index);
        put_number(rt, meta, "depth", self.list_depth -| 1);
        const ordered_value = value_module.from_boolean(ordered);
        node_modules.define_enumerable(rt, meta, "ordered", ordered_value);
        put_start(rt, meta, ordered, list.data);
        var checked: Value = undefined_value;
        if (block.data != 0) {
            checked = value_module.from_boolean(core.is_task_checked(block.data));
        }
        node_modules.define_enumerable(rt, meta, "checked", checked);
        return meta;
    }

    //
    // What the callback of a link or an image learns of it, or undefined for another span
    // (create_span_meta).
    //
    pub fn create_span_meta(self: *CallbackRenderer, span: core.Span) Value {
        const rt = self.rt;
        if (span.kind != .a and span.kind != .img) {
            return undefined_value;
        }
        const meta = object.create_plain_object(rt);
        const title = core.text_of(span.title);
        if (span.kind == .img) {
            put_text(rt, meta, "src", written_href(span));
        } else {
            put_text(rt, meta, "href", written_href(span));
        }
        if (title.len > 0) {
            put_text(rt, meta, "title", title);
        } else if (span.kind == .a) {
            node_modules.define_enumerable(rt, meta, "title", undefined_value);
        }
        return meta;
    }
};

//
// Defines property `name` of `target` as a number.
//
pub fn put_number(rt: *Runtime, target: Value, name: []const u8, number: u32) void {
    const value = value_module.from_number(@floatFromInt(number));
    node_modules.define_enumerable(rt, target, name, value);
}

//
// Defines `start` of a list's or an item's meta object: an ordered list's first number, else
// undefined.
//
pub fn put_start(rt: *Runtime, meta: Value, ordered: bool, start: u32) void {
    if (ordered) {
        put_number(rt, meta, "start", start);
        return;
    }
    node_modules.define_enumerable(rt, meta, "start", undefined_value);
}

//
// An element of a document for React, named as its HTML tag, which is also the name its component
// has in react's second argument.
//
pub const Tag = enum {
    h1,
    h2,
    h3,
    h4,
    h5,
    h6,
    p,
    blockquote,
    ul,
    ol,
    li,
    pre,
    hr,
    html,
    table,
    thead,
    tbody,
    tr,
    th,
    td,
    em,
    strong,
    a,
    img,
    code,
    del,
    math,
    u,
    br,
};

//
// The tag of a block (get_block_type_tag and get_block_component).
//
pub fn block_tag(block: core.Block) Tag {
    return switch (block.kind) {
        .doc => unreachable,
        .h => switch (block.data) {
            1 => .h1,
            2 => .h2,
            3 => .h3,
            4 => .h4,
            5 => .h5,
            else => .h6,
        },
        .p => .p,
        .quote => .blockquote,
        .ul => .ul,
        .ol => .ol,
        .li => .li,
        .code => .pre,
        .hr => .hr,
        .html => .html,
        .table => .table,
        .thead => .thead,
        .tbody => .tbody,
        .tr => .tr,
        .th => .th,
        .td => .td,
    };
}

//
// The tag of a span (get_span_type_tag and get_span_component).
//
pub fn span_tag(kind: core.SpanType) Tag {
    return switch (kind) {
        .em => .em,
        .strong => .strong,
        .a, .wikilink => .a,
        .img => .img,
        .code => .code,
        .del => .del,
        .latexmath, .latexmath_display => .math,
        .u => .u,
    };
}

//
// An element that is open in a ReactRenderer: its children array and its block's data.
//
pub const ElementEntry = struct { children: Value, data: u32 = 0 };

//
// Makes React elements of a document (ParseRenderer). `stack` holds the children array of each
// open element, which `kept`, a JavaScript array, keeps from the collector; the rest it finds on
// the native stack.
//
pub const ReactRenderer = struct {
    rt: *Runtime,
    components: std.EnumArray(Tag, Value) = .initFill(undefined_value),
    stack: ArrayList(ElementEntry) = .empty,
    kept: Value,
    kind: Value,
    tracker: core.HeadingIdTracker,

    //
    // Frees the stack and the tracker.
    //
    pub fn deinit(self: *ReactRenderer, gpa: Allocator) void {
        self.stack.deinit(gpa);
        self.tracker.deinit(gpa);
    }

    //
    // Reads the components that stand for a tag: every value but undefined, null, an empty string
    // and a boolean (extract_components).
    //
    pub fn read_components(self: *ReactRenderer, given: Value) Thrown!void {
        if (!value_module.is_object(given)) {
            return;
        }
        for (std.enums.values(Tag)) |tag| {
            const value = try node_shared.property(self.rt, given, @tagName(tag));
            if (value_module.is_nullish(value) or value_module.is_boolean(value)) {
                continue;
            }
            if (value_module.is_string(value) and !conversions.to_boolean(value)) {
                continue;
            }
            self.components.set(tag, value);
        }
    }

    //
    // A React element of a type (JSReactElement__create).
    //
    pub fn create_element(self: *ReactRenderer, kind: Value, props: Value) Value {
        const rt = self.rt;
        const element = object.create_plain_object(rt);
        node_modules.define_enumerable(rt, element, "$$typeof", self.kind);
        node_modules.define_enumerable(rt, element, "type", kind);
        node_modules.define_enumerable(rt, element, "key", value_module.null_value);
        node_modules.define_enumerable(rt, element, "ref", value_module.null_value);
        node_modules.define_enumerable(rt, element, "props", props);
        return element;
    }

    //
    // Adds the element of a tag, its component as its type when it has one, to the children of
    // the innermost open element.
    //
    pub fn append_element(self: *ReactRenderer, tag: Tag, props: Value) void {
        var kind = self.components.get(tag);
        if (kind == undefined_value) {
            kind = node_shared.text_value(self.rt, @tagName(tag));
        }
        const element = self.create_element(kind, props);
        array.append(self.rt, self.stack.items[self.stack.items.len - 1].children, element);
    }

    //
    // Opens an element, a block with its data.
    //
    pub fn push_children(self: *ReactRenderer, gpa: Allocator, data: u32) core.RenderError!void {
        const children = node_shared.make_array(self.rt);
        array.append(self.rt, self.kept, children);
        try self.stack.append(gpa, .{ .children = children, .data = data });
    }

    //
    // Opens a block (enter_block_impl).
    //
    pub fn enter_block(
        self: *ReactRenderer,
        gpa: Allocator,
        block: core.Block,
    ) core.RenderError!void {
        try check_stack(self.rt);
        if (block.kind == .doc) {
            return;
        }
        if (block.kind == .h) {
            self.tracker.enter_heading();
        }
        try self.push_children(gpa, block.data);
    }

    //
    // Closes a block and adds its element (leave_block_impl).
    //
    pub fn leave_block(
        self: *ReactRenderer,
        gpa: Allocator,
        ended: core.Block,
    ) core.RenderError!void {
        try check_stack(self.rt);
        if (ended.kind == .doc or self.stack.items.len <= 1) {
            return;
        }
        const rt = self.rt;
        const entry = self.stack.pop().?;
        const children = entry.children;
        var block = ended;
        block.data = entry.data;
        const props = object.create_plain_object(rt);
        switch (block.kind) {
            .h => {
                if (try self.tracker.leave_heading(gpa)) |id| {
                    put_text(rt, props, "id", id);
                }
                self.tracker.clear_after_heading();
            },
            .ol => put_number(rt, props, "start", block.data),
            .li => {
                if (block.data != 0) {
                    const checked = value_module.from_boolean(core.is_task_checked(block.data));
                    node_modules.define_enumerable(rt, props, "checked", checked);
                }
            },
            .code => {
                if (block.language.size > 0) {
                    put_text(rt, props, "language", core.text_of(block.language));
                }
            },
            .th, .td => {
                const alignment = alignment_value(rt, block.data);
                if (alignment != undefined_value) {
                    node_modules.define_enumerable(rt, props, "align", alignment);
                }
            },
            else => {},
        }
        if (block.kind != .hr) {
            node_modules.define_enumerable(rt, props, "children", children);
        }
        self.append_element(block_tag(block), props);
    }

    //
    // Opens a span (enter_span_impl).
    //
    pub fn enter_span(
        self: *ReactRenderer,
        gpa: Allocator,
        span: core.Span,
    ) core.RenderError!void {
        _ = span;
        try check_stack(self.rt);
        try self.push_children(gpa, 0);
    }

    //
    // Closes a span and adds its element (leave_span_impl).
    //
    pub fn leave_span(
        self: *ReactRenderer,
        gpa: Allocator,
        span: core.Span,
    ) core.RenderError!void {
        try check_stack(self.rt);
        if (self.stack.items.len <= 1) {
            return;
        }
        const rt = self.rt;
        const children = self.stack.pop().?.children;
        const props = object.create_plain_object(rt);
        const title = core.text_of(span.title);
        switch (span.kind) {
            .a => put_text(rt, props, "href", written_href(span)),
            .img => put_text(rt, props, "src", written_href(span)),
            .wikilink => put_text(rt, props, "target", written_href(span)),
            .latexmath_display => {
                const display = value_module.from_boolean(true);
                node_modules.define_enumerable(rt, props, "display", display);
            },
            else => {},
        }
        if (title.len > 0) {
            put_text(rt, props, "title", title);
        }
        if (span.kind == .img) {
            try self.put_alt(gpa, props, children);
        } else {
            node_modules.define_enumerable(rt, props, "children", children);
        }
        self.append_element(span_tag(span.kind), props);
    }

    //
    // Defines an image's alt as the strings among its children, when it has any.
    //
    pub fn put_alt(
        self: *ReactRenderer,
        gpa: Allocator,
        props: Value,
        children: Value,
    ) core.RenderError!void {
        var alt: ArrayList(u8) = .empty;
        defer alt.deinit(gpa);
        for (array.dense_elements_of(children)) |child| {
            if (value_module.is_string(child)) {
                const text_of_child = node_url.utf8_of_string(self.rt, child);
                defer gpa.free(text_of_child);
                try alt.appendSlice(gpa, text_of_child);
            }
        }
        if (alt.items.len > 0) {
            put_text(self.rt, props, "alt", alt.items);
        }
    }

    //
    // Adds a text to the children of the innermost open element, a hard line break as a br
    // element (text_impl).
    //
    pub fn text(
        self: *ReactRenderer,
        gpa: Allocator,
        kind: core.TextType,
        content: []const u8,
    ) core.RenderError!void {
        try check_stack(self.rt);
        try self.tracker.track_text(gpa, kind, content);
        var bytes: [8]u8 = undefined;
        var shown = content;
        switch (kind) {
            .br => return self.append_element(.br, object.create_plain_object(self.rt)),
            .softbr => shown = "\n",
            .null_char => shown = "\xef\xbf\xbd",
            .entity => shown = core.decode_entity(content, &bytes) orelse content,
            else => {},
        }
        const children = self.stack.items[self.stack.items.len - 1].children;
        array.append(self.rt, children, node_url.value_of_utf8(self.rt, shown));
    }
};

test {
    _ = @import("bun-markdown.test.zig");
}
