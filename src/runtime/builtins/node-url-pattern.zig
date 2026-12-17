//
// Compiles one URL component pattern string into a regular expression source and a
// list of capture group names, following the URL Pattern Standard as Node v26
// implements URLPattern. The caller in node-url.zig owns the URLPattern object, the
// pattern string constructor and the input canonicalisation. The caller strips one
// leading question mark from a search pattern, one leading hash from a hash pattern
// and one trailing colon from a protocol pattern before calling here, as the
// standard's processing of a URLPatternInit does. This file imports only the
// standard library so its tests run without the rest of the runtime.
//

const std = @import("std");

const assert = std.debug.assert;

//
// One component of a URL that a pattern can constrain. The order matches the order
// the standard lists the components in, which the caller also uses for exec results.
//
pub const Component = enum {
    //
    // The scheme of the URL, without its trailing colon.
    //
    protocol,

    //
    // The user name part of the authority, percent-encoded.
    //
    username,

    //
    // The password part of the authority, percent-encoded.
    //
    password,

    //
    // The host name, in ASCII form with punycode labels where needed.
    //
    hostname,

    //
    // The port number as decimal text, or empty text for a default port.
    //
    port,

    //
    // The path of the URL, percent-encoded.
    //
    pathname,

    //
    // The query of the URL, without its leading question mark.
    //
    search,

    //
    // The fragment of the URL, without its leading hash.
    //
    hash,
};

//
// The result of compiling one component pattern. The caller matches the regular
// expression source against the canonicalised component value with no flags, and
// reads each capture group under the matching name in the group name list.
//
pub const Compiled = struct {
    //
    // The owned regular expression source, anchored at both ends. Fixed text is
    // canonicalised and escaped inside it, so it needs no flags.
    //
    regex_source: []u8,

    //
    // The owned capture group names in capture order. A named group gives its name
    // and an unnamed group gives its index among unnamed groups as decimal text,
    // starting at "0".
    //
    group_names: [][]u8,

    //
    // Whether any group in the pattern carried a custom regular expression in
    // parentheses, which the caller reports as hasRegExpGroups.
    //
    has_regexp_groups: bool,

    //
    // Frees the regular expression source and every group name with the allocator
    // that allocated them, so the caller releases a compiled component in one call.
    //
    pub fn deinit(self: *Compiled, allocator: std.mem.Allocator) void {
        assert(self.regex_source.len >= 6);
        assert(self.group_names.len <= self.regex_source.len);
        allocator.free(self.regex_source);
        for (self.group_names) |group_name| {
            allocator.free(group_name);
        }
        allocator.free(self.group_names);
        self.regex_source = &.{};
        self.group_names = &.{};
        self.has_regexp_groups = false;
    }
};

//
// Returns the pattern a component gets when the caller supplies no pattern for it.
// Node v26 gives every component the full wildcard, port included, so an omitted
// component matches every value and captures it as group "0".
//
pub fn default_pattern(component: Component) []const u8 {
    assert(@intFromEnum(component) <= @intFromEnum(Component.hash));
    assert(@tagName(component).len > 0);
    return "*";
}

//
// Compiles the pattern string for one component into an anchored regular expression
// source and its capture group names, canonicalising fixed text for the component
// as the standard requires. The pattern is UTF-8 text. Returns null when the
// pattern has a syntax error, when fixed text cannot canonicalise for the
// component, or when a custom regular expression is not valid. The caller owns the
// result and frees it with deinit.
//
pub fn compile_component(
    allocator: std.mem.Allocator,
    component: Component,
    pattern: []const u8,
) std.mem.Allocator.Error!?Compiled {
    assert(pattern.len <= 0x7fff_ffff);
    assert(@tagName(component).len > 0);
    if (!std.unicode.utf8ValidateSlice(pattern)) {
        return null;
    }
    var parser = __Parser{
        .allocator = allocator,
        .component = component,
        .pattern = pattern,
        .index = 0,
        .lookahead = null,
        .parts = .empty,
        .group_names = .empty,
        .unnamed_count = 0,
        .has_regexp_groups = false,
        .pending = .empty,
        .pending_last_code_point = 0,
        .pending_last_escaped = false,
        .pending_has_last = false,
    };
    defer __parser_deinit(&parser);
    __parse_pattern(&parser) catch |parse_error| {
        switch (parse_error) {
            error.Syntax => {
                return null;
            },
            error.OutOfMemory => {
                return error.OutOfMemory;
            },
        }
    };
    const group_count: u32 = @intCast(parser.group_names.items.len);
    for (parser.parts.items) |part| {
        if (part.kind == .custom_regexp) {
            if (!__validate_custom_regexp(part.value, group_count)) {
                return null;
            }
        }
    }
    const regex_source = try __generate_regex_source(allocator, parser.parts.items);
    errdefer allocator.free(regex_source);
    const group_names = try parser.group_names.toOwnedSlice(allocator);
    parser.group_names = .empty;
    assert(regex_source.len >= 6);
    assert(group_names.len == group_count);
    return Compiled{
        .regex_source = regex_source,
        .group_names = group_names,
        .has_regexp_groups = parser.has_regexp_groups,
    };
}

//
// The error set the parser returns. A syntax error becomes a null result in the
// entry point above, and an allocation error reaches the caller unchanged.
//
pub const __ParseError = error{Syntax} || std.mem.Allocator.Error;

//
// How many times a pattern part may repeat, from the modifier after the part.
//
pub const __Modifier = enum {
    //
    // The part appears exactly once.
    //
    none,

    //
    // The part appears zero times or once, from a question mark modifier.
    //
    optional,

    //
    // The part appears zero or more times, from an asterisk modifier.
    //
    zero_or_more,

    //
    // The part appears one or more times, from a plus modifier.
    //
    one_or_more,
};

//
// The kind of one parsed pattern part, which decides how its regular expression
// text is generated.
//
pub const __PartKind = enum {
    //
    // Canonicalised fixed text that must appear as it stands.
    //
    fixed_text,

    //
    // A capture group with a custom regular expression from parentheses.
    //
    custom_regexp,

    //
    // A named capture group with the component's default regular expression.
    //
    segment_wildcard,

    //
    // An unnamed capture group from an asterisk, matching every code point.
    //
    full_wildcard,
};

//
// One parsed pattern part. A capture part carries the fixed text before it inside
// its group as its prefix and the fixed text after it inside its group as its
// suffix, and both travel with the capture when a modifier makes it repeat or
// makes it optional.
//
pub const __Part = struct {
    //
    // The kind of the part.
    //
    kind: __PartKind,

    //
    // The modifier after the part, which decides how often it may repeat.
    //
    modifier: __Modifier,

    //
    // The owned canonicalised fixed text before the capture inside its group, or
    // the slash before a pathname capture outside a group. Empty for fixed text.
    //
    prefix: []u8,

    //
    // The owned canonicalised fixed text after the capture inside its group.
    // Empty for fixed text and for captures outside a group.
    //
    suffix: []u8,

    //
    // The owned canonicalised fixed text, or the regular expression source of the
    // capture group for the other kinds.
    //
    value: []u8,
};

//
// The kind of one token in a pattern string.
//
pub const __TokenKind = enum {
    //
    // One fixed code point, escaped with a backslash or standing alone.
    //
    char,

    //
    // A group name after a colon.
    //
    name,

    //
    // The contents of a parenthesised custom regular expression.
    //
    regexp,

    //
    // An asterisk, which starts a full wildcard or modifies the part before it.
    //
    asterisk,

    //
    // An opening brace, which starts a group.
    //
    open,

    //
    // A closing brace, which ends a group.
    //
    close,

    //
    // A question mark or plus modifier.
    //
    modifier,

    //
    // The end of the pattern string.
    //
    end,

    //
    // Text the tokenizer refuses, such as a colon with no name after it.
    //
    invalid,
};

//
// One token in a pattern string. The text field borrows from the pattern string,
// so a token stays valid only while the pattern string does.
//
pub const __Token = struct {
    //
    // The kind of the token.
    //
    kind: __TokenKind,

    //
    // The code point of a char token. Zero for the other kinds.
    //
    code_point: u21,

    //
    // Whether a char token was escaped with a backslash. An escaped slash before
    // a pathname capture stays fixed text instead of becoming its prefix.
    //
    escaped: bool,

    //
    // The borrowed text of a char, name or regexp token.
    //
    text: []const u8,

    //
    // The byte of a modifier token, a question mark or a plus sign. Zero for the
    // other kinds.
    //
    modifier_byte: u8,
};

//
// The state of one pattern parse. The parts and group names it collects move to
// the caller on success and are freed here on every other path.
//
pub const __Parser = struct {
    //
    // The allocator every owned slice in the parse comes from.
    //
    allocator: std.mem.Allocator,

    //
    // The component being compiled, which decides canonicalisation and the
    // default regular expression of a named group.
    //
    component: Component,

    //
    // The borrowed pattern string being parsed.
    //
    pattern: []const u8,

    //
    // The byte offset of the next token in the pattern string.
    //
    index: u32,

    //
    // The next token, read early so the parser can decide what follows a part.
    //
    lookahead: ?__Token,

    //
    // The parts parsed so far, in pattern order.
    //
    parts: std.ArrayList(__Part),

    //
    // The capture group names parsed so far, in capture order.
    //
    group_names: std.ArrayList([]u8),

    //
    // How many unnamed capture groups have been named so far, which is also the
    // decimal name of the next unnamed group.
    //
    unnamed_count: u32,

    //
    // Whether any part so far carried a custom regular expression.
    //
    has_regexp_groups: bool,

    //
    // The raw fixed text collected since the last part, before canonicalisation.
    //
    pending: std.ArrayList(u8),

    //
    // The last code point added to the pending fixed text.
    //
    pending_last_code_point: u21,

    //
    // Whether the last code point added to the pending fixed text was escaped.
    //
    pending_last_escaped: bool,

    //
    // Whether the pending fixed text holds at least one code point.
    //
    pending_has_last: bool,
};

//
// Frees every part, group name and buffer the parser still owns. The entry point
// calls this on every path, after moving the group names out on success.
//
pub fn __parser_deinit(parser: *__Parser) void {
    assert(parser.index <= parser.pattern.len);
    assert(parser.unnamed_count <= parser.group_names.items.len + parser.parts.items.len);
    for (parser.parts.items) |part| {
        parser.allocator.free(part.prefix);
        parser.allocator.free(part.suffix);
        parser.allocator.free(part.value);
    }
    parser.parts.deinit(parser.allocator);
    for (parser.group_names.items) |group_name| {
        parser.allocator.free(group_name);
    }
    parser.group_names.deinit(parser.allocator);
    parser.pending.deinit(parser.allocator);
}

//
// Parses the whole pattern string into parts and group names on the parser, so
// the entry point can generate the regular expression from the parts.
//
pub fn __parse_pattern(parser: *__Parser) __ParseError!void {
    assert(parser.parts.items.len == 0);
    assert(parser.pending.items.len == 0);
    while (true) {
        const token = __parser_next(parser);
        switch (token.kind) {
            .char => {
                try __pending_append(parser, token);
            },
            .open => {
                try __flush_pending(parser);
                try __parse_group(parser);
            },
            .name, .regexp, .asterisk => {
                try __parse_capture_part(parser, token);
            },
            .end => {
                try __flush_pending(parser);
                return;
            },
            .close, .modifier, .invalid => {
                return error.Syntax;
            },
        }
    }
}

//
// Parses one capture part outside a group, from its first token. A slash directly
// before a pathname capture becomes the prefix of the capture, so an optional or
// repeating capture takes its slash with it, as Node does for "/a/:x?".
//
pub fn __parse_capture_part(parser: *__Parser, token: __Token) __ParseError!void {
    assert(token.kind == .name or token.kind == .regexp or token.kind == .asterisk);
    assert(parser.index <= parser.pattern.len);
    var prefix: []u8 = try __dupe_text(parser.allocator, "");
    if (parser.component == .pathname) {
        if (parser.pending_has_last and !parser.pending_last_escaped) {
            if (parser.pending_last_code_point == '/') {
                parser.allocator.free(prefix);
                prefix = __dupe_text(parser.allocator, "/") catch |alloc_error| {
                    return alloc_error;
                };
                parser.pending.items.len -= 1;
                parser.pending_has_last = parser.pending.items.len > 0;
            }
        }
    }
    __flush_pending(parser) catch |parse_error| {
        parser.allocator.free(prefix);
        return parse_error;
    };
    const suffix: []u8 = __dupe_text(parser.allocator, "") catch |alloc_error| {
        parser.allocator.free(prefix);
        return alloc_error;
    };
    try __finish_capture_part(parser, token, prefix, suffix, true, null);
}

//
// Parses one group in braces after its opening brace. A group holds fixed text
// alone, or fixed text around one capture, and a modifier may follow the closing
// brace. The fixed text before the capture becomes its prefix and the fixed text
// after it becomes its suffix.
//
pub fn __parse_group(parser: *__Parser) __ParseError!void {
    assert(parser.pending.items.len == 0);
    assert(parser.index <= parser.pattern.len);
    var prefix_raw: std.ArrayList(u8) = .empty;
    defer prefix_raw.deinit(parser.allocator);
    var suffix_raw: std.ArrayList(u8) = .empty;
    defer suffix_raw.deinit(parser.allocator);
    var capture_token: ?__Token = null;
    var capture_regexp_text: ?[]const u8 = null;
    while (true) {
        const token = __parser_next(parser);
        switch (token.kind) {
            .char => {
                if (capture_token == null) {
                    try prefix_raw.appendSlice(parser.allocator, token.text);
                } else {
                    try suffix_raw.appendSlice(parser.allocator, token.text);
                }
            },
            .name, .regexp, .asterisk => {
                if (capture_token != null) {
                    return error.Syntax;
                }
                capture_token = token;
                if (token.kind == .name) {
                    if (__parser_peek(parser).kind == .regexp) {
                        capture_regexp_text = __parser_next(parser).text;
                    }
                }
            },
            .close => {
                break;
            },
            .open, .modifier, .end, .invalid => {
                return error.Syntax;
            },
        }
    }
    if (capture_token) |token| {
        const regexp_text = capture_regexp_text;
        try __finish_group_capture(parser, token, prefix_raw.items, suffix_raw.items, regexp_text);
    } else {
        try __finish_group_fixed(parser, prefix_raw.items);
    }
}

//
// Finishes a group that holds one capture, canonicalising its prefix and suffix
// for the component before the part is added. The custom regular expression text
// is the parenthesised text after a group name inside the braces, when one was
// written there.
//
pub fn __finish_group_capture(
    parser: *__Parser,
    token: __Token,
    prefix_raw: []const u8,
    suffix_raw: []const u8,
    custom_regexp_text: ?[]const u8,
) __ParseError!void {
    assert(token.kind == .name or token.kind == .regexp or token.kind == .asterisk);
    assert(std.unicode.utf8ValidateSlice(prefix_raw));
    assert(std.unicode.utf8ValidateSlice(suffix_raw));
    const prefix = try __canonicalise_fixed(parser.allocator, parser.component, prefix_raw);
    if (prefix == null) {
        return error.Syntax;
    }
    const suffix = __canonicalise_fixed(
        parser.allocator,
        parser.component,
        suffix_raw,
    ) catch |alloc_error| {
        parser.allocator.free(prefix.?);
        return alloc_error;
    };
    if (suffix == null) {
        parser.allocator.free(prefix.?);
        return error.Syntax;
    }
    try __finish_capture_part(parser, token, prefix.?, suffix.?, false, custom_regexp_text);
}

//
// Finishes a group that holds fixed text alone, adding it as a fixed part with
// the modifier after the closing brace. Empty fixed text adds no part, because
// repeating or skipping empty text matches the same values as no part at all.
//
pub fn __finish_group_fixed(parser: *__Parser, fixed_raw: []const u8) __ParseError!void {
    assert(std.unicode.utf8ValidateSlice(fixed_raw));
    assert(parser.index <= parser.pattern.len);
    const modifier = __consume_modifier(parser);
    const value = try __canonicalise_fixed(parser.allocator, parser.component, fixed_raw);
    if (value == null) {
        return error.Syntax;
    }
    if (value.?.len == 0) {
        parser.allocator.free(value.?);
        return;
    }
    const prefix: []u8 = __dupe_text(parser.allocator, "") catch |alloc_error| {
        parser.allocator.free(value.?);
        return alloc_error;
    };
    const suffix: []u8 = __dupe_text(parser.allocator, "") catch |alloc_error| {
        parser.allocator.free(prefix);
        parser.allocator.free(value.?);
        return alloc_error;
    };
    const part = __Part{
        .kind = .fixed_text,
        .modifier = modifier,
        .prefix = prefix,
        .suffix = suffix,
        .value = value.?,
    };
    parser.parts.append(parser.allocator, part) catch |alloc_error| {
        parser.allocator.free(part.prefix);
        parser.allocator.free(part.suffix);
        parser.allocator.free(part.value);
        return alloc_error;
    };
}

//
// Finishes one capture part from its first token, its prefix and its suffix,
// reading a custom regular expression after a name outside a group or taking the
// one read inside a group, then reading the modifier after the part and adding
// the part and its group name. The prefix and suffix move into the part on
// success and are freed on every error path here.
//
pub fn __finish_capture_part(
    parser: *__Parser,
    token: __Token,
    prefix: []u8,
    suffix: []u8,
    read_custom_regexp: bool,
    custom_regexp_text: ?[]const u8,
) __ParseError!void {
    assert(token.kind == .name or token.kind == .regexp or token.kind == .asterisk);
    assert(std.unicode.utf8ValidateSlice(prefix));
    assert(std.unicode.utf8ValidateSlice(suffix));
    var kind: __PartKind = .segment_wildcard;
    var value: []u8 = undefined;
    var group_name: []u8 = undefined;
    if (token.kind == .name) {
        group_name = __dupe_text(parser.allocator, token.text) catch |alloc_error| {
            parser.allocator.free(prefix);
            parser.allocator.free(suffix);
            return alloc_error;
        };
        if (__name_is_taken(parser, token.text)) {
            parser.allocator.free(group_name);
            parser.allocator.free(prefix);
            parser.allocator.free(suffix);
            return error.Syntax;
        }
        var regexp_text: ?[]const u8 = custom_regexp_text;
        if (read_custom_regexp and __parser_peek(parser).kind == .regexp) {
            regexp_text = __parser_next(parser).text;
        }
        if (regexp_text) |custom_text| {
            kind = .custom_regexp;
            value = __dupe_text(parser.allocator, custom_text) catch |alloc_error| {
                parser.allocator.free(group_name);
                parser.allocator.free(prefix);
                parser.allocator.free(suffix);
                return alloc_error;
            };
        } else {
            kind = .segment_wildcard;
            const default_source = __default_regexp_source(parser.component);
            value = __dupe_text(parser.allocator, default_source) catch |alloc_error| {
                parser.allocator.free(group_name);
                parser.allocator.free(prefix);
                parser.allocator.free(suffix);
                return alloc_error;
            };
        }
    } else {
        group_name = std.fmt.allocPrint(
            parser.allocator,
            "{d}",
            .{parser.unnamed_count},
        ) catch |alloc_error| {
            parser.allocator.free(prefix);
            parser.allocator.free(suffix);
            return alloc_error;
        };
        parser.unnamed_count += 1;
        if (token.kind == .regexp) {
            kind = .custom_regexp;
            value = __dupe_text(parser.allocator, token.text) catch |alloc_error| {
                parser.allocator.free(group_name);
                parser.allocator.free(prefix);
                parser.allocator.free(suffix);
                return alloc_error;
            };
        } else {
            kind = .full_wildcard;
            value = __dupe_text(parser.allocator, ".*") catch |alloc_error| {
                parser.allocator.free(group_name);
                parser.allocator.free(prefix);
                parser.allocator.free(suffix);
                return alloc_error;
            };
        }
    }
    if (kind == .custom_regexp) {
        parser.has_regexp_groups = true;
    }
    const modifier = __consume_modifier(parser);
    const part = __Part{
        .kind = kind,
        .modifier = modifier,
        .prefix = prefix,
        .suffix = suffix,
        .value = value,
    };
    parser.group_names.append(parser.allocator, group_name) catch |alloc_error| {
        parser.allocator.free(group_name);
        parser.allocator.free(part.prefix);
        parser.allocator.free(part.suffix);
        parser.allocator.free(part.value);
        return alloc_error;
    };
    parser.parts.append(parser.allocator, part) catch |alloc_error| {
        const removed_name = parser.group_names.pop().?;
        parser.allocator.free(removed_name);
        parser.allocator.free(part.prefix);
        parser.allocator.free(part.suffix);
        parser.allocator.free(part.value);
        return alloc_error;
    };
}

//
// Checks whether a group name is already used by an earlier capture, because a
// pattern may not repeat a group name.
//
pub fn __name_is_taken(parser: *__Parser, name: []const u8) bool {
    assert(name.len > 0);
    assert(parser.group_names.items.len <= parser.parts.items.len);
    for (parser.group_names.items) |group_name| {
        if (std.mem.eql(u8, group_name, name)) {
            return true;
        }
    }
    return false;
}

//
// Returns the default regular expression source of a named group for a component.
// A pathname group stops at a slash and a hostname group stops at a dot, and a
// group in every other component takes at least one code point of any kind.
//
pub fn __default_regexp_source(component: Component) []const u8 {
    assert(@tagName(component).len > 0);
    assert(@intFromEnum(component) <= @intFromEnum(Component.hash));
    switch (component) {
        .pathname => {
            return "[^\\/]+?";
        },
        .hostname => {
            return "[^.]+?";
        },
        else => {
            return ".+?";
        },
    }
}

//
// Reads the modifier after a part when one follows, consuming its token, and
// returns the modifier it means. An asterisk here modifies the part before it
// instead of starting a full wildcard.
//
pub fn __consume_modifier(parser: *__Parser) __Modifier {
    assert(parser.index <= parser.pattern.len);
    assert(parser.parts.items.len <= parser.pattern.len);
    const token = __parser_peek(parser);
    switch (token.kind) {
        .asterisk => {
            _ = __parser_next(parser);
            return .zero_or_more;
        },
        .modifier => {
            _ = __parser_next(parser);
            if (token.modifier_byte == '?') {
                return .optional;
            }
            assert(token.modifier_byte == '+');
            return .one_or_more;
        },
        else => {
            return .none;
        },
    }
}

//
// Appends one fixed code point to the pending fixed text and records it as the
// last code point, so a slash before a pathname capture can become its prefix.
//
pub fn __pending_append(parser: *__Parser, token: __Token) __ParseError!void {
    assert(token.kind == .char);
    assert(token.text.len > 0);
    try parser.pending.appendSlice(parser.allocator, token.text);
    parser.pending_last_code_point = token.code_point;
    parser.pending_last_escaped = token.escaped;
    parser.pending_has_last = true;
}

//
// Canonicalises the pending fixed text and adds it as a fixed part, then clears
// the pending text. Fixed text that canonicalises to empty text adds no part.
//
pub fn __flush_pending(parser: *__Parser) __ParseError!void {
    assert(std.unicode.utf8ValidateSlice(parser.pending.items));
    assert(parser.index <= parser.pattern.len);
    if (parser.pending.items.len == 0) {
        parser.pending_has_last = false;
        return;
    }
    const value = try __canonicalise_fixed(
        parser.allocator,
        parser.component,
        parser.pending.items,
    );
    parser.pending.clearRetainingCapacity();
    parser.pending_has_last = false;
    if (value == null) {
        return error.Syntax;
    }
    if (value.?.len == 0) {
        parser.allocator.free(value.?);
        return;
    }
    const prefix: []u8 = __dupe_text(parser.allocator, "") catch |alloc_error| {
        parser.allocator.free(value.?);
        return alloc_error;
    };
    const suffix: []u8 = __dupe_text(parser.allocator, "") catch |alloc_error| {
        parser.allocator.free(prefix);
        parser.allocator.free(value.?);
        return alloc_error;
    };
    const part = __Part{
        .kind = .fixed_text,
        .modifier = .none,
        .prefix = prefix,
        .suffix = suffix,
        .value = value.?,
    };
    parser.parts.append(parser.allocator, part) catch |alloc_error| {
        parser.allocator.free(part.prefix);
        parser.allocator.free(part.suffix);
        parser.allocator.free(part.value);
        return alloc_error;
    };
}

//
// Returns the next token without consuming it, reading it into the lookahead
// slot first when the slot is empty.
//
pub fn __parser_peek(parser: *__Parser) __Token {
    assert(parser.index <= parser.pattern.len);
    assert(parser.pattern.len <= 0x7fff_ffff);
    if (parser.lookahead == null) {
        parser.lookahead = __read_token(parser);
    }
    return parser.lookahead.?;
}

//
// Consumes and returns the next token, taking the lookahead token when one was
// read early.
//
pub fn __parser_next(parser: *__Parser) __Token {
    assert(parser.index <= parser.pattern.len);
    assert(parser.pattern.len <= 0x7fff_ffff);
    if (parser.lookahead) |token| {
        parser.lookahead = null;
        return token;
    }
    return __read_token(parser);
}

//
// Reads one token from the pattern string at the parser offset and moves the
// offset past it. Text the standard refuses, such as a colon with no group name
// after it or a regular expression with an unescaped opening parenthesis inside
// it, comes back as an invalid token for the parser to refuse.
//
pub fn __read_token(parser: *__Parser) __Token {
    assert(parser.index <= parser.pattern.len);
    assert(std.unicode.utf8ValidateSlice(parser.pattern));
    const pattern = parser.pattern;
    if (parser.index >= pattern.len) {
        return __make_token(.end, 0, false, "", 0);
    }
    const start: u32 = parser.index;
    const first_byte = pattern[start];
    switch (first_byte) {
        '\\' => {
            if (start + 1 >= pattern.len) {
                parser.index = @intCast(pattern.len);
                return __make_token(.invalid, 0, false, "", 0);
            }
            const decoded = __decode_code_point(pattern, start + 1);
            parser.index = start + 1 + decoded.length;
            const text = pattern[start + 1 .. parser.index];
            return __make_token(.char, decoded.code_point, true, text, 0);
        },
        ':' => {
            return __read_name_token(parser);
        },
        '(' => {
            return __read_regexp_token(parser);
        },
        '*' => {
            parser.index = start + 1;
            return __make_token(.asterisk, 0, false, pattern[start .. start + 1], 0);
        },
        '{' => {
            parser.index = start + 1;
            return __make_token(.open, 0, false, pattern[start .. start + 1], 0);
        },
        '}' => {
            parser.index = start + 1;
            return __make_token(.close, 0, false, pattern[start .. start + 1], 0);
        },
        '?', '+' => {
            parser.index = start + 1;
            return __make_token(.modifier, 0, false, pattern[start .. start + 1], first_byte);
        },
        else => {
            const decoded = __decode_code_point(pattern, start);
            parser.index = start + decoded.length;
            const text = pattern[start..parser.index];
            return __make_token(.char, decoded.code_point, false, text, 0);
        },
    }
}

//
// Builds one token from its fields, so every token the tokenizer returns has
// every field set.
//
pub fn __make_token(
    kind: __TokenKind,
    code_point: u21,
    escaped: bool,
    text: []const u8,
    modifier_byte: u8,
) __Token {
    assert(code_point <= 0x10ffff);
    assert(modifier_byte == 0 or modifier_byte == '?' or modifier_byte == '+');
    return __Token{
        .kind = kind,
        .code_point = code_point,
        .escaped = escaped,
        .text = text,
        .modifier_byte = modifier_byte,
    };
}

//
// Reads a group name token after a colon. A name starts with an identifier start
// code point, a dollar sign or an underscore, and continues with identifier
// continue code points, dollar signs, underscores and joiner code points.
//
pub fn __read_name_token(parser: *__Parser) __Token {
    assert(parser.index < parser.pattern.len);
    assert(parser.pattern[parser.index] == ':');
    const pattern = parser.pattern;
    const start: u32 = parser.index;
    if (start + 1 >= pattern.len) {
        parser.index = @intCast(pattern.len);
        return __make_token(.invalid, 0, false, "", 0);
    }
    const first = __decode_code_point(pattern, start + 1);
    if (!__is_name_start(first.code_point)) {
        parser.index = start + 1 + first.length;
        return __make_token(.invalid, 0, false, "", 0);
    }
    var index: u32 = start + 1 + first.length;
    while (index < pattern.len) {
        const decoded = __decode_code_point(pattern, index);
        if (!__is_name_continue(decoded.code_point)) {
            break;
        }
        index += decoded.length;
    }
    parser.index = index;
    const text = pattern[start + 1 .. index];
    assert(text.len > 0);
    return __make_token(.name, 0, false, text, 0);
}

//
// Reads a custom regular expression token after an opening parenthesis. The
// contents run to the first unescaped closing parenthesis, and an unescaped
// opening parenthesis inside the contents makes the token invalid, as the
// standard requires.
//
pub fn __read_regexp_token(parser: *__Parser) __Token {
    assert(parser.index < parser.pattern.len);
    assert(parser.pattern[parser.index] == '(');
    const pattern = parser.pattern;
    const start: u32 = parser.index;
    var index: u32 = start + 1;
    while (index < pattern.len) {
        const byte = pattern[index];
        if (byte == '\\') {
            if (index + 1 >= pattern.len) {
                parser.index = @intCast(pattern.len);
                return __make_token(.invalid, 0, false, "", 0);
            }
            index += 2;
        } else if (byte == '(') {
            parser.index = index + 1;
            return __make_token(.invalid, 0, false, "", 0);
        } else if (byte == ')') {
            const text = pattern[start + 1 .. index];
            parser.index = index + 1;
            return __make_token(.regexp, 0, false, text, 0);
        } else {
            index += 1;
        }
    }
    parser.index = @intCast(pattern.len);
    return __make_token(.invalid, 0, false, "", 0);
}

//
// The result of decoding one UTF-8 code point: the code point and its length in
// bytes.
//
pub const __Decoded = struct {
    //
    // The decoded code point.
    //
    code_point: u21,

    //
    // The length of the code point in bytes, from one to four.
    //
    length: u32,
};

//
// Decodes the UTF-8 code point at a byte offset in text the caller has already
// checked is valid UTF-8, so the regular expression and name readers can walk
// code points instead of bytes.
//
pub fn __decode_code_point(text: []const u8, offset: u32) __Decoded {
    assert(offset < text.len);
    assert(std.unicode.utf8ValidateSlice(text));
    const length: u32 = std.unicode.utf8ByteSequenceLength(text[offset]) catch unreachable;
    const code_point = std.unicode.utf8Decode(text[offset .. offset + length]) catch unreachable;
    assert(length >= 1 and length <= 4);
    assert(code_point <= 0x10ffff);
    return __Decoded{
        .code_point = code_point,
        .length = length,
    };
}

//
// Checks whether a code point may start a group name. ASCII letters, the dollar
// sign and the underscore may, and so may most non-ASCII letters. Combining
// marks, punctuation blocks, symbol blocks and picture code points may not,
// which matches the identifier rules Node applies for the names programs write.
//
pub fn __is_name_start(code_point: u21) bool {
    assert(code_point <= 0x10ffff);
    assert(code_point != 0x200c or true);
    if (code_point >= 'A' and code_point <= 'Z') {
        return true;
    }
    if (code_point >= 'a' and code_point <= 'z') {
        return true;
    }
    if (code_point == '$' or code_point == '_') {
        return true;
    }
    if (code_point < 0xaa) {
        return false;
    }
    if (code_point == 0xd7 or code_point == 0xf7) {
        return false;
    }
    if (code_point >= 0xb2 and code_point <= 0xb9 and code_point != 0xb5) {
        return false;
    }
    if (code_point >= 0xbc and code_point <= 0xbe) {
        return false;
    }
    if (code_point >= 0x300 and code_point <= 0x36f) {
        return false;
    }
    if (code_point >= 0x2000 and code_point <= 0x2fff) {
        return false;
    }
    if (code_point >= 0x3000 and code_point <= 0x303f) {
        return false;
    }
    if (code_point >= 0xe000 and code_point <= 0xf8ff) {
        return false;
    }
    if (code_point >= 0xfe00 and code_point <= 0xfe6f) {
        return false;
    }
    if (code_point >= 0xff00 and code_point <= 0xff20) {
        return false;
    }
    if (code_point >= 0xff3b and code_point <= 0xff40) {
        return false;
    }
    if (code_point >= 0xff5b and code_point <= 0xff65) {
        return false;
    }
    if (code_point >= 0x1f000) {
        return false;
    }
    return true;
}

//
// Checks whether a code point may continue a group name. Every code point that
// may start a name may continue one, and so may digits, combining marks and the
// joiner code points the identifier rules allow inside a name.
//
pub fn __is_name_continue(code_point: u21) bool {
    assert(code_point <= 0x10ffff);
    assert(code_point != 0x200c or true);
    if (__is_name_start(code_point)) {
        return true;
    }
    if (code_point >= '0' and code_point <= '9') {
        return true;
    }
    if (code_point == 0x200c or code_point == 0x200d) {
        return true;
    }
    if (code_point >= 0x300 and code_point <= 0x36f) {
        return true;
    }
    if (code_point == 0xb7 or code_point == 0x387) {
        return true;
    }
    if (code_point >= 0x483 and code_point <= 0x489) {
        return true;
    }
    if (code_point >= 0x591 and code_point <= 0x5bd) {
        return true;
    }
    if (code_point == 0x203f or code_point == 0x2040) {
        return true;
    }
    if (code_point >= 0x1369 and code_point <= 0x1371) {
        return true;
    }
    if (code_point == 0x19da) {
        return true;
    }
    return false;
}

//
// Copies text into owned memory with the given allocator, so a part can own its
// prefix, suffix and value even when they start as borrowed pattern text.
//
pub fn __dupe_text(allocator: std.mem.Allocator, text: []const u8) std.mem.Allocator.Error![]u8 {
    assert(std.unicode.utf8ValidateSlice(text));
    assert(text.len <= 0x7fff_ffff);
    const copy = try allocator.dupe(u8, text);
    assert(copy.len == text.len);
    return copy;
}

//
// Canonicalises fixed text for a component and returns it as owned memory, or
// null when the text cannot stand in that component, such as a protocol fragment
// that starts with a digit. Tab, line feed and carriage return code points come
// out first, as they do when Node canonicalises fixed text through its URL
// parser. The caller owns the result.
//
pub fn __canonicalise_fixed(
    allocator: std.mem.Allocator,
    component: Component,
    raw_text: []const u8,
) std.mem.Allocator.Error!?[]u8 {
    assert(std.unicode.utf8ValidateSlice(raw_text));
    assert(raw_text.len <= 0x7fff_ffff);
    var cleaned: std.ArrayList(u8) = .empty;
    defer cleaned.deinit(allocator);
    for (raw_text) |byte| {
        if (byte != '\t' and byte != '\n' and byte != '\r') {
            try cleaned.append(allocator, byte);
        }
    }
    switch (component) {
        .protocol => {
            return __canonicalise_protocol(allocator, cleaned.items);
        },
        .hostname => {
            return __canonicalise_hostname(allocator, cleaned.items);
        },
        .port => {
            return __canonicalise_port(allocator, cleaned.items);
        },
        .username, .password, .pathname, .search, .hash => {
            return try __percent_encode_fixed(allocator, component, cleaned.items);
        },
    }
}

//
// Canonicalises a protocol fragment by checking it as a scheme fragment and
// lowercasing it, so "HTTP" becomes "http". Empty text stays empty, because a
// group prefix or suffix may be empty. Returns null for text a scheme cannot
// hold, which the caller turns into a syntax error.
//
pub fn __canonicalise_protocol(
    allocator: std.mem.Allocator,
    text: []const u8,
) std.mem.Allocator.Error!?[]u8 {
    assert(std.unicode.utf8ValidateSlice(text));
    assert(text.len <= 0x7fff_ffff);
    if (text.len == 0) {
        return try __dupe_text(allocator, "");
    }
    const first_byte = text[0];
    const first_is_letter = (first_byte >= 'A' and first_byte <= 'Z') or
        (first_byte >= 'a' and first_byte <= 'z');
    if (!first_is_letter) {
        return null;
    }
    var output: std.ArrayList(u8) = .empty;
    errdefer output.deinit(allocator);
    for (text) |byte| {
        const is_letter = (byte >= 'A' and byte <= 'Z') or (byte >= 'a' and byte <= 'z');
        const is_digit = byte >= '0' and byte <= '9';
        if (!is_letter and !is_digit and byte != '+' and byte != '-' and byte != '.') {
            output.deinit(allocator);
            return null;
        }
        try output.append(allocator, std.ascii.toLower(byte));
    }
    const result = try output.toOwnedSlice(allocator);
    assert(result.len == text.len);
    return result;
}

//
// Canonicalises a port fragment by reading its leading decimal digits, dropping
// leading zeroes and ignoring the text after the digits, as Node does for "080"
// and "80a". Empty text stays empty. Returns null when the fragment starts with
// a code point that is not a digit or when the number passes 65535.
//
pub fn __canonicalise_port(
    allocator: std.mem.Allocator,
    text: []const u8,
) std.mem.Allocator.Error!?[]u8 {
    assert(std.unicode.utf8ValidateSlice(text));
    assert(text.len <= 0x7fff_ffff);
    if (text.len == 0) {
        return try __dupe_text(allocator, "");
    }
    if (text[0] < '0' or text[0] > '9') {
        return null;
    }
    var value: u32 = 0;
    var index: u32 = 0;
    while (index < text.len) {
        const byte = text[index];
        if (byte < '0' or byte > '9') {
            break;
        }
        value = value * 10 + @as(u32, byte - '0');
        if (value > 65535) {
            return null;
        }
        index += 1;
    }
    assert(index > 0);
    assert(value <= 65535);
    const result = try std.fmt.allocPrint(allocator, "{d}", .{value});
    return result;
}

//
// Canonicalises a hostname fragment into ASCII form. Text from the first hash,
// slash, backslash or question mark onward comes off, as it does in Node, a
// forbidden host code point refuses the fragment, letters lowercase, fullwidth
// code points and dot equivalents map to their ASCII forms, and a label with
// non-ASCII code points becomes a punycode label. Returns null for a fragment a
// host cannot hold.
//
pub fn __canonicalise_hostname(
    allocator: std.mem.Allocator,
    text: []const u8,
) std.mem.Allocator.Error!?[]u8 {
    assert(std.unicode.utf8ValidateSlice(text));
    assert(text.len <= 0x7fff_ffff);
    var end_index: u32 = @intCast(text.len);
    var scan_index: u32 = 0;
    while (scan_index < text.len) {
        const byte = text[scan_index];
        if (byte == '#' or byte == '/' or byte == '\\' or byte == '?') {
            end_index = scan_index;
            break;
        }
        scan_index += 1;
    }
    const kept_text = text[0..end_index];
    if (kept_text.len == 0 and text.len > 0) {
        return null;
    }
    var mapped: std.ArrayList(u8) = .empty;
    defer mapped.deinit(allocator);
    var offset: u32 = 0;
    while (offset < kept_text.len) {
        const decoded = __decode_code_point(kept_text, offset);
        offset += decoded.length;
        if (__is_forbidden_host_code_point(decoded.code_point)) {
            return null;
        }
        const mapped_code_point = __map_host_code_point(decoded.code_point);
        var encoded_buffer: [4]u8 = undefined;
        const encoded_length = std.unicode.utf8Encode(
            mapped_code_point,
            &encoded_buffer,
        ) catch unreachable;
        try mapped.appendSlice(allocator, encoded_buffer[0..encoded_length]);
    }
    var output: std.ArrayList(u8) = .empty;
    errdefer output.deinit(allocator);
    var label_start: u32 = 0;
    var label_index: u32 = 0;
    while (label_index <= mapped.items.len) {
        const at_end = label_index == mapped.items.len;
        if (at_end or mapped.items[label_index] == '.') {
            const label = mapped.items[label_start..label_index];
            const written = try __append_host_label(allocator, &output, label);
            if (!written) {
                output.deinit(allocator);
                return null;
            }
            if (!at_end) {
                try output.append(allocator, '.');
            }
            label_start = label_index + 1;
        }
        label_index += 1;
    }
    const result = try output.toOwnedSlice(allocator);
    assert(std.unicode.utf8ValidateSlice(result));
    return result;
}

//
// Checks whether a code point is forbidden in a host fragment. Controls, the
// space and the authority punctuation a host cannot hold refuse the fragment,
// while the hash, slash, backslash and question mark end it earlier instead.
//
pub fn __is_forbidden_host_code_point(code_point: u21) bool {
    assert(code_point <= 0x10ffff);
    assert(code_point != '\t' or true);
    if (code_point <= 0x1f or code_point == 0x7f) {
        return true;
    }
    if (code_point >= 0x80 and code_point <= 0x9f) {
        return true;
    }
    switch (code_point) {
        ' ', '%', ':', '<', '>', '@', '[', ']', '^', '|' => {
            return true;
        },
        else => {
            return false;
        },
    }
}

//
// Maps one hostname code point to the form domain processing gives it before
// punycode: fullwidth code points become ASCII, dot equivalents become dots and
// common uppercase letters lowercase.
//
pub fn __map_host_code_point(code_point: u21) u21 {
    assert(code_point <= 0x10ffff);
    assert(code_point != 0x3002 or true);
    if (code_point >= 0xff01 and code_point <= 0xff5e) {
        return code_point - 0xfee0;
    }
    if (code_point == 0x3002 or code_point == 0xff0e or code_point == 0xff61) {
        return '.';
    }
    if (code_point >= 'A' and code_point <= 'Z') {
        return code_point + 32;
    }
    if (code_point >= 0xc0 and code_point <= 0xde and code_point != 0xd7) {
        return code_point + 32;
    }
    if (code_point >= 0x391 and code_point <= 0x3a1) {
        return code_point + 32;
    }
    if (code_point >= 0x3a3 and code_point <= 0x3ab) {
        return code_point + 32;
    }
    if (code_point >= 0x400 and code_point <= 0x40f) {
        return code_point + 80;
    }
    if (code_point >= 0x410 and code_point <= 0x42f) {
        return code_point + 32;
    }
    return code_point;
}

//
// Appends one hostname label to the output, copying an ASCII label as it stands
// and writing a label with non-ASCII code points as a punycode label. Returns
// false when the label cannot be encoded, which refuses the whole fragment.
//
pub fn __append_host_label(
    allocator: std.mem.Allocator,
    output: *std.ArrayList(u8),
    label: []const u8,
) std.mem.Allocator.Error!bool {
    assert(std.unicode.utf8ValidateSlice(label));
    assert(label.len <= 0x7fff_ffff);
    var has_non_ascii = false;
    for (label) |byte| {
        if (byte >= 0x80) {
            has_non_ascii = true;
        }
    }
    if (!has_non_ascii) {
        try output.appendSlice(allocator, label);
        return true;
    }
    const encoded = try __punycode_encode(allocator, label);
    if (encoded == null) {
        return false;
    }
    defer allocator.free(encoded.?);
    try output.appendSlice(allocator, "xn--");
    try output.appendSlice(allocator, encoded.?);
    return true;
}

//
// Encodes one hostname label with punycode, as domain processing does for a
// label with non-ASCII code points, so "münchen" becomes "mnchen-3ya". Returns
// null when the label is too long for the encoding arithmetic.
//
pub fn __punycode_encode(
    allocator: std.mem.Allocator,
    label: []const u8,
) std.mem.Allocator.Error!?[]u8 {
    assert(std.unicode.utf8ValidateSlice(label));
    assert(label.len > 0);
    var code_points: std.ArrayList(u21) = .empty;
    defer code_points.deinit(allocator);
    var offset: u32 = 0;
    while (offset < label.len) {
        const decoded = __decode_code_point(label, offset);
        try code_points.append(allocator, decoded.code_point);
        offset += decoded.length;
    }
    var output: std.ArrayList(u8) = .empty;
    errdefer output.deinit(allocator);
    var basic_count: u64 = 0;
    for (code_points.items) |code_point| {
        if (code_point < 0x80) {
            try output.append(allocator, @intCast(code_point));
            basic_count += 1;
        }
    }
    const total_count: u64 = @intCast(code_points.items.len);
    if (basic_count > 0 and basic_count < total_count) {
        try output.append(allocator, '-');
    }
    var handled_count: u64 = basic_count;
    var current_code_point: u64 = 128;
    var bias: u64 = 72;
    var delta: u64 = 0;
    while (handled_count < total_count) {
        var next_code_point: u64 = 0x10ffff + 1;
        for (code_points.items) |code_point| {
            if (code_point >= current_code_point and code_point < next_code_point) {
                next_code_point = code_point;
            }
        }
        const gap = next_code_point - current_code_point;
        if (gap > 0 and handled_count + 1 > (0xffff_ffff - delta) / gap) {
            output.deinit(allocator);
            return null;
        }
        delta += gap * (handled_count + 1);
        current_code_point = next_code_point;
        for (code_points.items) |code_point| {
            if (code_point < current_code_point) {
                delta += 1;
                if (delta > 0xffff_ffff) {
                    output.deinit(allocator);
                    return null;
                }
            } else if (code_point == current_code_point) {
                var remaining: u64 = delta;
                var step: u64 = 36;
                while (true) {
                    var threshold: u64 = 1;
                    if (step > bias) {
                        threshold = step - bias;
                        if (threshold > 26) {
                            threshold = 26;
                        }
                    }
                    if (remaining < threshold) {
                        break;
                    }
                    const digit_value = threshold + (remaining - threshold) % (36 - threshold);
                    try output.append(allocator, __punycode_digit(digit_value));
                    remaining = (remaining - threshold) / (36 - threshold);
                    step += 36;
                }
                try output.append(allocator, __punycode_digit(remaining));
                bias = __punycode_adapt(delta, handled_count + 1, handled_count == basic_count);
                delta = 0;
                handled_count += 1;
            }
        }
        delta += 1;
        current_code_point += 1;
    }
    const result = try output.toOwnedSlice(allocator);
    assert(result.len > 0);
    return result;
}

//
// Returns the punycode digit for a value from zero to thirty-five, using letters
// for the first twenty-six values and decimal digits for the rest.
//
pub fn __punycode_digit(value: u64) u8 {
    assert(value < 36);
    assert(value <= 35);
    if (value < 26) {
        return @intCast('a' + value);
    }
    return @intCast('0' + value - 26);
}

//
// Adapts the punycode bias after one code point is encoded, following the
// encoding rules so the next code point uses short digits.
//
pub fn __punycode_adapt(delta_input: u64, point_count: u64, first_time: bool) u64 {
    assert(point_count > 0);
    assert(delta_input <= 0xffff_ffff);
    var delta = delta_input;
    if (first_time) {
        delta = @divFloor(delta, 700);
    } else {
        delta = @divFloor(delta, 2);
    }
    delta += @divFloor(delta, point_count);
    var adapted: u64 = 0;
    while (delta > @divFloor((36 - 1) * 26, 2)) {
        delta = @divFloor(delta, 36 - 1);
        adapted += 36;
    }
    const result = adapted + @divFloor((36 - 1 + 1) * delta, delta + 38);
    assert(result <= 36 * 8);
    return result;
}

//
// Percent-encodes fixed text with the encode set of a component and returns it
// as owned memory. The username and password use the userinfo set, the pathname
// uses the path set, the search uses the query set and the hash uses the
// fragment set, each on top of the control set every component encodes.
//
pub fn __percent_encode_fixed(
    allocator: std.mem.Allocator,
    component: Component,
    text: []const u8,
) std.mem.Allocator.Error![]u8 {
    assert(std.unicode.utf8ValidateSlice(text));
    assert(component != .protocol and component != .hostname and component != .port);
    var output: std.ArrayList(u8) = .empty;
    errdefer output.deinit(allocator);
    var offset: u32 = 0;
    while (offset < text.len) {
        const decoded = __decode_code_point(text, offset);
        const code_point_bytes = text[offset .. offset + decoded.length];
        offset += decoded.length;
        if (__should_percent_encode(component, decoded.code_point)) {
            for (code_point_bytes) |byte| {
                try __append_percent_encoded_byte(allocator, &output, byte);
            }
        } else {
            try output.appendSlice(allocator, code_point_bytes);
        }
    }
    const result = try output.toOwnedSlice(allocator);
    assert(std.unicode.utf8ValidateSlice(result));
    return result;
}

//
// Checks whether a code point percent-encodes in a component. Controls and
// non-ASCII code points encode everywhere here, and each component adds its own
// punctuation, matching the values Node gives for fixed text in each component.
//
pub fn __should_percent_encode(component: Component, code_point: u21) bool {
    assert(code_point <= 0x10ffff);
    assert(component != .protocol and component != .hostname and component != .port);
    if (code_point <= 0x1f or code_point > 0x7e) {
        return true;
    }
    switch (component) {
        .hash => {
            return code_point == ' ' or code_point == '"' or code_point == '<' or
                code_point == '>' or code_point == '`';
        },
        .search => {
            return code_point == ' ' or code_point == '"' or code_point == '#' or
                code_point == '<' or code_point == '>';
        },
        .pathname => {
            return code_point == ' ' or code_point == '"' or code_point == '#' or
                code_point == '<' or code_point == '>' or code_point == '?' or
                code_point == '^' or code_point == '`' or code_point == '{' or
                code_point == '}';
        },
        .username, .password => {
            return code_point == ' ' or code_point == '"' or code_point == '#' or
                code_point == '<' or code_point == '>' or code_point == '?' or
                code_point == '^' or code_point == '`' or code_point == '{' or
                code_point == '}' or code_point == '/' or code_point == ':' or
                code_point == ';' or code_point == '=' or code_point == '@' or
                code_point == '[' or code_point == '\\' or code_point == ']' or
                code_point == '|';
        },
        else => {
            unreachable;
        },
    }
}

//
// Appends one byte to the output as a percent sign and two uppercase hexadecimal
// digits, which is how a canonicalised component value writes encoded bytes.
//
pub fn __append_percent_encoded_byte(
    allocator: std.mem.Allocator,
    output: *std.ArrayList(u8),
    byte: u8,
) std.mem.Allocator.Error!void {
    assert(output.items.len <= 0x7fff_ffff);
    assert(byte <= 0xff);
    const hex_digits = "0123456789ABCDEF";
    try output.append(allocator, '%');
    try output.append(allocator, hex_digits[byte >> 4]);
    try output.append(allocator, hex_digits[byte & 0x0f]);
}

//
// Generates the anchored regular expression source for the parsed parts. Fixed
// text escapes into the source, a capture becomes one capture group, and a
// repeating capture with a prefix or suffix captures its repetitions joined by
// the suffix and prefix, so "/a/:x*" captures "b/c" for the pathname "/a/b/c".
//
pub fn __generate_regex_source(
    allocator: std.mem.Allocator,
    parts: []const __Part,
) std.mem.Allocator.Error![]u8 {
    assert(parts.len <= 0x7fff_ffff);
    assert(@sizeOf(__Part) > 0);
    var output: std.ArrayList(u8) = .empty;
    errdefer output.deinit(allocator);
    try output.appendSlice(allocator, "^(?:");
    for (parts) |part| {
        try __append_part_regex(allocator, &output, part);
    }
    try output.appendSlice(allocator, ")$");
    const result = try output.toOwnedSlice(allocator);
    assert(result.len >= 6);
    return result;
}

//
// Appends the regular expression text of one part to the output, following the
// generation rules of the standard for its kind and modifier.
//
pub fn __append_part_regex(
    allocator: std.mem.Allocator,
    output: *std.ArrayList(u8),
    part: __Part,
) std.mem.Allocator.Error!void {
    assert(part.value.len > 0);
    assert(std.unicode.utf8ValidateSlice(part.value));
    if (part.kind == .fixed_text) {
        try __append_fixed_part_regex(allocator, output, part);
        return;
    }
    if (part.prefix.len == 0 and part.suffix.len == 0) {
        try __append_bare_capture_regex(allocator, output, part);
        return;
    }
    try __append_grouped_capture_regex(allocator, output, part);
}

//
// Appends the regular expression text of a fixed part, wrapping it in a
// non-capturing group when its modifier repeats it or makes it optional.
//
pub fn __append_fixed_part_regex(
    allocator: std.mem.Allocator,
    output: *std.ArrayList(u8),
    part: __Part,
) std.mem.Allocator.Error!void {
    assert(part.kind == .fixed_text);
    assert(part.prefix.len == 0 and part.suffix.len == 0);
    if (part.modifier == .none) {
        try __append_regex_escaped(allocator, output, part.value);
        return;
    }
    try output.appendSlice(allocator, "(?:");
    try __append_regex_escaped(allocator, output, part.value);
    try output.append(allocator, ')');
    try output.append(allocator, __modifier_byte(part.modifier));
}

//
// Appends the regular expression text of a capture with no prefix and no suffix.
// A repeating capture wraps its repetitions in one capture group, so the group
// holds every repetition joined together.
//
pub fn __append_bare_capture_regex(
    allocator: std.mem.Allocator,
    output: *std.ArrayList(u8),
    part: __Part,
) std.mem.Allocator.Error!void {
    assert(part.kind != .fixed_text);
    assert(part.prefix.len == 0 and part.suffix.len == 0);
    switch (part.modifier) {
        .none => {
            try output.append(allocator, '(');
            try output.appendSlice(allocator, part.value);
            try output.append(allocator, ')');
        },
        .optional => {
            try output.append(allocator, '(');
            try output.appendSlice(allocator, part.value);
            try output.appendSlice(allocator, ")?");
        },
        .zero_or_more, .one_or_more => {
            try output.appendSlice(allocator, "((?:");
            try output.appendSlice(allocator, part.value);
            try output.append(allocator, ')');
            try output.append(allocator, __modifier_byte(part.modifier));
            try output.append(allocator, ')');
        },
    }
}

//
// Appends the regular expression text of a capture with a prefix or a suffix.
// The prefix and suffix travel with the capture under its modifier, and a
// repeating capture joins its repetitions with the suffix and prefix inside one
// capture group.
//
pub fn __append_grouped_capture_regex(
    allocator: std.mem.Allocator,
    output: *std.ArrayList(u8),
    part: __Part,
) std.mem.Allocator.Error!void {
    assert(part.kind != .fixed_text);
    assert(part.prefix.len > 0 or part.suffix.len > 0);
    switch (part.modifier) {
        .none => {
            try __append_regex_escaped(allocator, output, part.prefix);
            try output.append(allocator, '(');
            try output.appendSlice(allocator, part.value);
            try output.append(allocator, ')');
            try __append_regex_escaped(allocator, output, part.suffix);
        },
        .optional => {
            try output.appendSlice(allocator, "(?:");
            try __append_regex_escaped(allocator, output, part.prefix);
            try output.append(allocator, '(');
            try output.appendSlice(allocator, part.value);
            try output.append(allocator, ')');
            try __append_regex_escaped(allocator, output, part.suffix);
            try output.appendSlice(allocator, ")?");
        },
        .zero_or_more, .one_or_more => {
            try output.appendSlice(allocator, "(?:");
            try __append_regex_escaped(allocator, output, part.prefix);
            try output.appendSlice(allocator, "((?:");
            try output.appendSlice(allocator, part.value);
            try output.appendSlice(allocator, ")(?:");
            try __append_regex_escaped(allocator, output, part.suffix);
            try __append_regex_escaped(allocator, output, part.prefix);
            try output.appendSlice(allocator, "(?:");
            try output.appendSlice(allocator, part.value);
            try output.appendSlice(allocator, "))*");
            try output.append(allocator, ')');
            try __append_regex_escaped(allocator, output, part.suffix);
            try output.append(allocator, ')');
            try output.append(allocator, __modifier_byte(part.modifier));
        },
    }
}

//
// Returns the regular expression byte for a modifier that is not the absence of
// a modifier, so generation writes the modifier the pattern carried.
//
pub fn __modifier_byte(modifier: __Modifier) u8 {
    assert(modifier != .none);
    assert(@intFromEnum(modifier) <= @intFromEnum(__Modifier.one_or_more));
    switch (modifier) {
        .optional => {
            return '?';
        },
        .zero_or_more => {
            return '*';
        },
        .one_or_more => {
            return '+';
        },
        .none => {
            unreachable;
        },
    }
}

//
// Appends fixed text to the output with regular expression syntax bytes escaped,
// so the text matches itself in the generated source. Canonicalised fixed text
// is ASCII, because every component encodes or refuses non-ASCII fixed text
// except a hostname label, which punycode turns into ASCII.
//
pub fn __append_regex_escaped(
    allocator: std.mem.Allocator,
    output: *std.ArrayList(u8),
    text: []const u8,
) std.mem.Allocator.Error!void {
    assert(std.unicode.utf8ValidateSlice(text));
    assert(text.len <= 0x7fff_ffff);
    for (text) |byte| {
        assert(byte < 0x80);
        if (__is_regex_syntax_byte(byte)) {
            try output.append(allocator, '\\');
        }
        try output.append(allocator, byte);
    }
}

//
// Checks whether a byte is regular expression syntax outside a character class,
// which fixed text must escape to match itself.
//
pub fn __is_regex_syntax_byte(byte: u8) bool {
    assert(byte < 0x80);
    assert(byte != 0 or true);
    switch (byte) {
        '\\', '^', '$', '.', '|', '?', '*', '+', '(', ')', '[', ']', '{', '}' => {
            return true;
        },
        else => {
            return false;
        },
    }
}

//
// The kind of one item inside a custom regular expression, which decides whether
// a quantifier may follow it and whether it can stand at the end of a range.
//
pub const __RegexpItem = enum {
    //
    // An item a quantifier may repeat, such as a code point or a class.
    //
    atom,

    //
    // A single code point, which can stand at either end of a class range. The
    // code point travels beside this kind in the reader result.
    //
    single,

    //
    // A set of code points, such as a class escape or a nested class.
    //
    set,

    //
    // An assertion, such as a word boundary, which a quantifier may not repeat.
    //
    assertion,

    //
    // Text the regular expression rules refuse.
    //
    invalid,
};

//
// The result of reading one escape or class item in a custom regular expression:
// its kind, the code point when it is a single code point, and the offset after
// it.
//
pub const __RegexpRead = struct {
    //
    // The kind of the item read.
    //
    item: __RegexpItem,

    //
    // The code point of a single item. Zero for the other kinds.
    //
    code_point: u21,

    //
    // The byte offset after the item.
    //
    index: u32,
};

//
// Validates a custom regular expression from parentheses as Node does when it
// compiles the component with the unicode sets flag. The group count is the
// number of capture groups in the whole component, which bounds a backreference.
// Returns false for an expression Node refuses, so the pattern is a syntax error.
//
pub fn __validate_custom_regexp(text: []const u8, group_count: u32) bool {
    assert(std.unicode.utf8ValidateSlice(text));
    assert(group_count <= 0x7fff_ffff);
    if (text.len == 0) {
        return false;
    }
    var index: u32 = 0;
    var can_quantify = false;
    while (index < text.len) {
        const byte = text[index];
        switch (byte) {
            '|' => {
                index += 1;
                can_quantify = false;
            },
            '^', '$' => {
                index += 1;
                can_quantify = false;
            },
            '.' => {
                index += 1;
                can_quantify = true;
            },
            '[' => {
                const read_result = __validate_regexp_class(text, index, group_count);
                if (read_result.item == .invalid) {
                    return false;
                }
                index = read_result.index;
                can_quantify = true;
            },
            '\\' => {
                const read_result = __read_regexp_escape(text, index, group_count, false);
                if (read_result.item == .invalid) {
                    return false;
                }
                index = read_result.index;
                can_quantify = read_result.item != .assertion;
            },
            '*', '+', '?' => {
                if (!can_quantify) {
                    return false;
                }
                index += 1;
                if (index < text.len and text[index] == '?') {
                    index += 1;
                }
                can_quantify = false;
            },
            '{' => {
                if (!can_quantify) {
                    return false;
                }
                const quantifier_end = __read_brace_quantifier(text, index);
                if (quantifier_end == null) {
                    return false;
                }
                index = quantifier_end.?;
                if (index < text.len and text[index] == '?') {
                    index += 1;
                }
                can_quantify = false;
            },
            ']', '}', '(', ')' => {
                return false;
            },
            else => {
                const decoded = __decode_code_point(text, index);
                index += decoded.length;
                can_quantify = true;
            },
        }
    }
    assert(index == text.len);
    return true;
}

//
// Reads a brace quantifier at an offset and returns the offset after it, or null
// when the braces hold no valid quantifier. A quantifier is a count, a count and
// a comma, or two counts with the second at least the first.
//
pub fn __read_brace_quantifier(text: []const u8, start: u32) ?u32 {
    assert(start < text.len);
    assert(text[start] == '{');
    var index: u32 = start + 1;
    const first_count = __read_decimal_count(text, &index);
    if (first_count == null) {
        return null;
    }
    if (index < text.len and text[index] == '}') {
        return index + 1;
    }
    if (index >= text.len or text[index] != ',') {
        return null;
    }
    index += 1;
    if (index < text.len and text[index] == '}') {
        return index + 1;
    }
    const second_count = __read_decimal_count(text, &index);
    if (second_count == null) {
        return null;
    }
    if (second_count.? < first_count.?) {
        return null;
    }
    if (index < text.len and text[index] == '}') {
        return index + 1;
    }
    return null;
}

//
// Reads a decimal count at an offset, moving the offset past its digits, and
// returns the count capped above every count a pattern can use. Returns null
// when no digit stands at the offset.
//
pub fn __read_decimal_count(text: []const u8, index: *u32) ?u64 {
    assert(index.* <= text.len);
    assert(text.len <= 0x7fff_ffff);
    var value: u64 = 0;
    var digit_count: u32 = 0;
    while (index.* < text.len) {
        const byte = text[index.*];
        if (byte < '0' or byte > '9') {
            break;
        }
        if (value <= 0xffff_ffff) {
            value = value * 10 + @as(u64, byte - '0');
        }
        digit_count += 1;
        index.* += 1;
    }
    if (digit_count == 0) {
        return null;
    }
    assert(value > 0 or digit_count > 0);
    return value;
}

//
// Validates a character class at an offset and returns the offset after its
// closing bracket. Nested classes, intersection and subtraction operators and
// string literals follow the unicode sets rules Node compiles with, and a range
// needs a single code point at each end in rising order.
//
pub fn __validate_regexp_class(text: []const u8, start: u32, group_count: u32) __RegexpRead {
    assert(start < text.len);
    assert(text[start] == '[');
    var index: u32 = start + 1;
    if (index < text.len and text[index] == '^') {
        index += 1;
    }
    var previous_item: __RegexpItem = .invalid;
    var previous_code_point: u21 = 0;
    var has_previous = false;
    while (index < text.len) {
        const byte = text[index];
        if (byte == ']') {
            return __make_regexp_read(.set, 0, index + 1);
        }
        if (byte == '&' and index + 1 < text.len and text[index + 1] == '&') {
            if (!has_previous) {
                return __make_regexp_read(.invalid, 0, index);
            }
            if (index + 2 >= text.len or text[index + 2] == ']') {
                return __make_regexp_read(.invalid, 0, index);
            }
            index += 2;
            has_previous = false;
            previous_item = .invalid;
            continue;
        }
        if (byte == '-' and index + 1 < text.len and text[index + 1] == '-') {
            if (!has_previous) {
                return __make_regexp_read(.invalid, 0, index);
            }
            if (index + 2 >= text.len or text[index + 2] == ']') {
                return __make_regexp_read(.invalid, 0, index);
            }
            index += 2;
            has_previous = false;
            previous_item = .invalid;
            continue;
        }
        if (byte == '-') {
            if (!has_previous or previous_item != .single) {
                return __make_regexp_read(.invalid, 0, index);
            }
            const range_end = __read_class_item(text, index + 1, group_count);
            if (range_end.item != .single) {
                return __make_regexp_read(.invalid, 0, index);
            }
            if (range_end.code_point < previous_code_point) {
                return __make_regexp_read(.invalid, 0, index);
            }
            index = range_end.index;
            previous_item = .set;
            previous_code_point = 0;
            has_previous = true;
            continue;
        }
        const item_read = __read_class_item(text, index, group_count);
        if (item_read.item == .invalid) {
            return item_read;
        }
        index = item_read.index;
        previous_item = item_read.item;
        previous_code_point = item_read.code_point;
        has_previous = true;
    }
    return __make_regexp_read(.invalid, 0, index);
}

//
// Reads one item inside a character class at an offset: a nested class, an
// escape or a single code point. Syntax code points a class must escape refuse
// the item, as the unicode sets rules require.
//
pub fn __read_class_item(text: []const u8, start: u32, group_count: u32) __RegexpRead {
    assert(start <= text.len);
    assert(group_count <= 0x7fff_ffff);
    if (start >= text.len) {
        return __make_regexp_read(.invalid, 0, start);
    }
    const byte = text[start];
    if (byte == '[') {
        return __validate_regexp_class(text, start, group_count);
    }
    if (byte == '\\') {
        return __read_regexp_escape(text, start, group_count, true);
    }
    switch (byte) {
        '(', ')', '{', '}', '/', '|', ']' => {
            return __make_regexp_read(.invalid, 0, start);
        },
        else => {
            const decoded = __decode_code_point(text, start);
            return __make_regexp_read(.single, decoded.code_point, start + decoded.length);
        },
    }
}

//
// Builds one regular expression read result from its fields, so every reader
// returns a result with every field set.
//
pub fn __make_regexp_read(item: __RegexpItem, code_point: u21, index: u32) __RegexpRead {
    assert(code_point <= 0x10ffff);
    assert(index <= 0x7fff_ffff);
    return __RegexpRead{
        .item = item,
        .code_point = code_point,
        .index = index,
    };
}

//
// Reads one escape in a custom regular expression at its backslash and returns
// the kind of item it means and the offset after it. Class escapes, property
// escapes, code point escapes and backreferences follow the unicode sets rules,
// and an escape of a letter with no meaning there refuses the expression.
//
pub fn __read_regexp_escape(
    text: []const u8,
    start: u32,
    group_count: u32,
    in_class: bool,
) __RegexpRead {
    assert(start < text.len);
    assert(text[start] == '\\');
    if (start + 1 >= text.len) {
        return __make_regexp_read(.invalid, 0, start);
    }
    const escaped = __decode_code_point(text, start + 1);
    const code_point = escaped.code_point;
    const after_escape: u32 = start + 1 + escaped.length;
    switch (code_point) {
        'd', 'D', 's', 'S', 'w', 'W' => {
            return __make_regexp_read(.set, 0, after_escape);
        },
        'b' => {
            if (in_class) {
                return __make_regexp_read(.single, 0x08, after_escape);
            }
            return __make_regexp_read(.assertion, 0, after_escape);
        },
        'B' => {
            if (in_class) {
                return __make_regexp_read(.invalid, 0, start);
            }
            return __make_regexp_read(.assertion, 0, after_escape);
        },
        'f' => {
            return __make_regexp_read(.single, 0x0c, after_escape);
        },
        'n' => {
            return __make_regexp_read(.single, '\n', after_escape);
        },
        'r' => {
            return __make_regexp_read(.single, '\r', after_escape);
        },
        't' => {
            return __make_regexp_read(.single, '\t', after_escape);
        },
        'v' => {
            return __make_regexp_read(.single, 0x0b, after_escape);
        },
        '0' => {
            if (after_escape < text.len) {
                const next_byte = text[after_escape];
                if (next_byte >= '0' and next_byte <= '9') {
                    return __make_regexp_read(.invalid, 0, start);
                }
            }
            return __make_regexp_read(.single, 0, after_escape);
        },
        '1', '2', '3', '4', '5', '6', '7', '8', '9' => {
            if (in_class) {
                return __make_regexp_read(.invalid, 0, start);
            }
            const reference: u32 = @intCast(code_point - '0');
            if (reference > group_count) {
                return __make_regexp_read(.invalid, 0, start);
            }
            return __make_regexp_read(.atom, 0, after_escape);
        },
        'x' => {
            const hex_value = __read_hex_digits(text, after_escape, 2);
            if (hex_value == null) {
                return __make_regexp_read(.invalid, 0, start);
            }
            return __make_regexp_read(.single, @intCast(hex_value.?), after_escape + 2);
        },
        'u' => {
            return __read_unicode_escape(text, start, after_escape);
        },
        'c' => {
            if (after_escape >= text.len) {
                return __make_regexp_read(.invalid, 0, start);
            }
            const control_letter = text[after_escape];
            const is_letter = (control_letter >= 'A' and control_letter <= 'Z') or
                (control_letter >= 'a' and control_letter <= 'z');
            if (!is_letter) {
                return __make_regexp_read(.invalid, 0, start);
            }
            const control_value: u21 = @intCast(control_letter & 0x1f);
            return __make_regexp_read(.single, control_value, after_escape + 1);
        },
        'p', 'P' => {
            return __read_property_escape(text, start, after_escape);
        },
        'q' => {
            if (!in_class) {
                return __make_regexp_read(.invalid, 0, start);
            }
            return __read_string_literal_escape(text, start, after_escape);
        },
        else => {
            if (__is_escapable_regexp_code_point(code_point, in_class)) {
                return __make_regexp_read(.single, code_point, after_escape);
            }
            return __make_regexp_read(.invalid, 0, start);
        },
    }
}

//
// Checks whether a code point may stand escaped in a custom regular expression.
// Syntax code points may everywhere, and the reserved punctuation of a character
// class may inside a class.
//
pub fn __is_escapable_regexp_code_point(code_point: u21, in_class: bool) bool {
    assert(code_point <= 0x10ffff);
    assert(code_point != '\\' or true);
    switch (code_point) {
        '^', '$', '\\', '.', '*', '+', '?', '(', ')', '[', ']', '{', '}', '|', '/' => {
            return true;
        },
        else => {
            if (!in_class) {
                return false;
            }
        },
    }
    switch (code_point) {
        '-', '&', '!', '#', '%', ',', ':', ';', '<', '=', '>', '@', '`', '~', '"', '\'' => {
            return true;
        },
        else => {
            return false;
        },
    }
}

//
// Reads a unicode escape after its letter, in braces or as four hexadecimal
// digits, and returns the code point it means. A value past the last code point
// refuses the expression.
//
pub fn __read_unicode_escape(text: []const u8, start: u32, after_letter: u32) __RegexpRead {
    assert(start < text.len);
    assert(after_letter <= text.len);
    if (after_letter < text.len and text[after_letter] == '{') {
        var index: u32 = after_letter + 1;
        var value: u64 = 0;
        var digit_count: u32 = 0;
        while (index < text.len and text[index] != '}') {
            const digit_value = __hex_digit_value(text[index]);
            if (digit_value == null) {
                return __make_regexp_read(.invalid, 0, start);
            }
            value = value * 16 + digit_value.?;
            if (value > 0x10ffff) {
                return __make_regexp_read(.invalid, 0, start);
            }
            digit_count += 1;
            index += 1;
        }
        if (digit_count == 0 or index >= text.len) {
            return __make_regexp_read(.invalid, 0, start);
        }
        return __make_regexp_read(.single, @intCast(value), index + 1);
    }
    const hex_value = __read_hex_digits(text, after_letter, 4);
    if (hex_value == null) {
        return __make_regexp_read(.invalid, 0, start);
    }
    return __make_regexp_read(.single, @intCast(hex_value.?), after_letter + 4);
}

//
// Reads a property escape after its letter and checks the property name in its
// braces, so a name Node refuses refuses the whole expression here as well.
//
pub fn __read_property_escape(text: []const u8, start: u32, after_letter: u32) __RegexpRead {
    assert(start < text.len);
    assert(after_letter <= text.len);
    if (after_letter >= text.len or text[after_letter] != '{') {
        return __make_regexp_read(.invalid, 0, start);
    }
    var index: u32 = after_letter + 1;
    while (index < text.len and text[index] != '}') {
        index += 1;
    }
    if (index >= text.len or index == after_letter + 1) {
        return __make_regexp_read(.invalid, 0, start);
    }
    const property_text = text[after_letter + 1 .. index];
    if (!__is_valid_property_text(property_text)) {
        return __make_regexp_read(.invalid, 0, start);
    }
    return __make_regexp_read(.set, 0, index + 1);
}

//
// Reads a string literal escape inside a character class, which holds strings
// separated by vertical bars in braces, and returns the offset after its closing
// brace.
//
pub fn __read_string_literal_escape(text: []const u8, start: u32, after_letter: u32) __RegexpRead {
    assert(start < text.len);
    assert(after_letter <= text.len);
    if (after_letter >= text.len or text[after_letter] != '{') {
        return __make_regexp_read(.invalid, 0, start);
    }
    var index: u32 = after_letter + 1;
    while (index < text.len) {
        const byte = text[index];
        if (byte == '}') {
            return __make_regexp_read(.set, 0, index + 1);
        }
        if (byte == '\\') {
            if (index + 1 >= text.len) {
                return __make_regexp_read(.invalid, 0, start);
            }
            index += 2;
        } else if (byte == '{') {
            return __make_regexp_read(.invalid, 0, start);
        } else {
            index += 1;
        }
    }
    return __make_regexp_read(.invalid, 0, start);
}

//
// Reads an exact count of hexadecimal digits at an offset and returns their
// value, or null when fewer digits stand there.
//
pub fn __read_hex_digits(text: []const u8, start: u32, digit_count: u32) ?u64 {
    assert(start <= text.len);
    assert(digit_count > 0 and digit_count <= 6);
    if (start + digit_count > text.len) {
        return null;
    }
    var value: u64 = 0;
    var index: u32 = start;
    while (index < start + digit_count) {
        const digit_value = __hex_digit_value(text[index]);
        if (digit_value == null) {
            return null;
        }
        value = value * 16 + digit_value.?;
        index += 1;
    }
    assert(value <= 0xffffff);
    return value;
}

//
// Returns the value of one hexadecimal digit byte, or null when the byte is not
// a hexadecimal digit.
//
pub fn __hex_digit_value(byte: u8) ?u64 {
    assert(byte <= 0xff);
    assert(byte != 0 or true);
    if (byte >= '0' and byte <= '9') {
        return @as(u64, byte - '0');
    }
    if (byte >= 'a' and byte <= 'f') {
        return @as(u64, byte - 'a' + 10);
    }
    if (byte >= 'A' and byte <= 'F') {
        return @as(u64, byte - 'A' + 10);
    }
    return null;
}

//
// Checks the text inside a property escape. A name with an equals sign names a
// property and a value, and a name alone must be a category or a binary property
// Node accepts.
//
pub fn __is_valid_property_text(property_text: []const u8) bool {
    assert(property_text.len > 0);
    assert(property_text.len <= 0x7fff_ffff);
    var equals_index: ?u32 = null;
    var index: u32 = 0;
    while (index < property_text.len) {
        if (property_text[index] == '=') {
            equals_index = index;
            break;
        }
        index += 1;
    }
    if (equals_index) |split_index| {
        const property_name = property_text[0..split_index];
        const property_value = property_text[split_index + 1 ..];
        if (property_value.len == 0) {
            return false;
        }
        for (property_value) |byte| {
            const is_letter = (byte >= 'A' and byte <= 'Z') or (byte >= 'a' and byte <= 'z');
            const is_digit = byte >= '0' and byte <= '9';
            if (!is_letter and !is_digit and byte != '_' and byte != '-') {
                return false;
            }
        }
        const known_properties = [_][]const u8{
            "gc",
            "General_Category",
            "sc",
            "Script",
            "scx",
            "Script_Extensions",
        };
        for (known_properties) |known_property| {
            if (std.mem.eql(u8, property_name, known_property)) {
                return true;
            }
        }
        return false;
    }
    const known_names = [_][]const u8{
        "Any",
        "ASCII",
        "ASCII_Hex_Digit",
        "Alphabetic",
        "Assigned",
        "Bidi_Control",
        "C",
        "Case_Ignorable",
        "Cased",
        "Cc",
        "Cf",
        "Changes_When_Casefolded",
        "Changes_When_Casemapped",
        "Changes_When_Lowercased",
        "Changes_When_NFKC_Casefolded",
        "Changes_When_Titlecased",
        "Changes_When_Uppercased",
        "Cn",
        "Co",
        "Control",
        "Cs",
        "Dash",
        "Default_Ignorable_Code_Point",
        "Deprecated",
        "Diacritic",
        "Emoji",
        "Emoji_Component",
        "Emoji_Modifier",
        "Emoji_Modifier_Base",
        "Emoji_Presentation",
        "Extended_Pictographic",
        "Extender",
        "Format",
        "Grapheme_Base",
        "Grapheme_Extend",
        "Hex_Digit",
        "ID_Continue",
        "ID_Start",
        "IDS_Binary_Operator",
        "IDS_Trinary_Operator",
        "Ideographic",
        "Join_Control",
        "L",
        "Letter",
        "Line_Separator",
        "Ll",
        "Lm",
        "Lo",
        "Logical_Order_Exception",
        "Lowercase",
        "Lowercase_Letter",
        "Lt",
        "Lu",
        "M",
        "Mark",
        "Math",
        "Mc",
        "Me",
        "Mn",
        "Modifier_Letter",
        "Modifier_Symbol",
        "N",
        "Nd",
        "Nl",
        "No",
        "Noncharacter_Code_Point",
        "Nonspacing_Mark",
        "Number",
        "Other",
        "Other_Letter",
        "Other_Number",
        "Other_Punctuation",
        "Other_Symbol",
        "P",
        "Paragraph_Separator",
        "Pattern_Syntax",
        "Pattern_White_Space",
        "Pc",
        "Pd",
        "Pe",
        "Pf",
        "Pi",
        "Po",
        "Private_Use",
        "Ps",
        "Punctuation",
        "Quotation_Mark",
        "Radical",
        "Regional_Indicator",
        "S",
        "Sc",
        "Sentence_Terminal",
        "Separator",
        "Sk",
        "Sm",
        "So",
        "Soft_Dotted",
        "Space_Separator",
        "Spacing_Mark",
        "Surrogate",
        "Symbol",
        "Terminal_Punctuation",
        "Titlecase_Letter",
        "Unassigned",
        "Unified_Ideograph",
        "Uppercase",
        "Uppercase_Letter",
        "Variation_Selector",
        "White_Space",
        "XID_Continue",
        "XID_Start",
        "Z",
        "Zl",
        "Zp",
        "Zs",
    };
    for (known_names) |known_name| {
        if (std.mem.eql(u8, property_text, known_name)) {
            return true;
        }
    }
    return false;
}

test {
    _ = @import("node-url-pattern.test.zig");
}
