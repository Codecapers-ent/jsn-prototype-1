//
// Colors one line of JavaScript or TypeScript in a code block for Bun.markdown.ansi. A port of
// QuickAndDirtyJavaScriptSyntaxHighlighter of Bun's src/bun_core/fmt.rs, without the hiding of
// secrets that Bun turns on elsewhere.
//

const std = @import("std");

const Allocator = std.mem.Allocator;
const ArrayList = std.ArrayList;

//
// What ends every style.
//
pub const reset = "\x1b[0m";

//
// The names of the languages that are colored (is_js_lang).
//
pub const javascript_names = [_][]const u8{
    "js", "javascript", "jsx", "mjs", "cjs", "ts", "typescript", "tsx", "mts", "cts",
};

//
// The keywords that are magenta.
//
pub const magenta_keywords = [_][]const u8{
    "async", "await", "case", "catch", "class", "const", "continue", "debugger", "default", "do",
    "else", "export", "extends", "finally", "for", "function", "if", "import", "in", "instanceof",
    "let", "new", "package", "return", "static", "super", "switch", "throw", "break", "try",
    "typeof", "var", "void", "while", "with", "yield",
};

//
// The keywords that are blue.
//
pub const blue_keywords = [_][]const u8{
    "abstract", "as", "enum", "implements", "interface", "private", "protected", "public", "type",
    "string", "number", "boolean", "symbol", "any", "object", "unknown", "never", "namespace",
    "declare", "readonly",
};

//
// The keywords that are orange.
//
pub const orange_keywords = [_][]const u8{
    "false", "null", "this", "true", "undefined",
};

//
// The keywords that are red.
//
pub const red_keywords = [_][]const u8{
    "delete",
};

//
// The color of a keyword, or null for another word (Keyword::color_code).
//
pub fn keyword_color(word: []const u8) ?[]const u8 {
    if (is_one_of(word, &magenta_keywords)) {
        return "\x1b[35m";
    }
    if (is_one_of(word, &blue_keywords)) {
        return "\x1b[34m";
    }
    if (is_one_of(word, &orange_keywords)) {
        return "\x1b[33m";
    }
    if (is_one_of(word, &red_keywords)) {
        return "\x1b[31m";
    }
    return null;
}

//
// Whether a word is in a list.
//
pub fn is_one_of(word: []const u8, list: []const []const u8) bool {
    for (list) |entry| {
        if (std.mem.eql(u8, word, entry)) {
            return true;
        }
    }
    return false;
}

//
// Whether a code block's language is colored.
//
pub fn is_javascript(language: []const u8) bool {
    for (javascript_names) |name| {
        if (std.ascii.eqlIgnoreCase(language, name)) {
            return true;
        }
    }
    return false;
}

//
// Whether a byte starts an identifier.
//
pub fn starts_identifier(byte: u8) bool {
    return std.ascii.isAlphabetic(byte) or byte == '$' or byte == '_' or byte > 0x7f;
}

//
// The index after the identifier bytes at `start`.
//
pub fn identifier_end(text: []const u8, start: usize) usize {
    var index = start;
    while (index < text.len) : (index += 1) {
        if (!starts_identifier(text[index]) and !std.ascii.isDigit(text[index])) {
            return index;
        }
    }
    return index;
}

//
// Writes text in a style.
//
pub fn write_style(
    gpa: Allocator,
    out: *ArrayList(u8),
    style: []const u8,
    text: []const u8,
) Allocator.Error!void {
    try out.appendSlice(gpa, reset);
    try out.appendSlice(gpa, style);
    try out.appendSlice(gpa, text);
    try out.appendSlice(gpa, reset);
}

//
// The word a line's keyword before says how to color: after `new` a call is bold, after the
// keywords that name a type its name is bold and blue, and after `import` comes `from`.
//
pub const After = enum { nothing, new, type_name, import };

//
// What a keyword says of the next word, or null for `as`, which says nothing new.
//
pub fn after_keyword(word: []const u8) ?After {
    if (std.mem.eql(u8, word, "as")) {
        return null;
    }
    if (std.mem.eql(u8, word, "new")) {
        return .new;
    }
    if (std.mem.eql(u8, word, "import")) {
        return .import;
    }
    const type_keywords = [_][]const u8{
        "abstract", "namespace", "declare", "type", "interface",
    };
    if (is_one_of(word, &type_keywords)) {
        return .type_name;
    }
    return .nothing;
}

//
// Writes one line in color.
//
pub fn write_highlighted(
    gpa: Allocator,
    out: *ArrayList(u8),
    line: []const u8,
) Allocator.Error!void {
    var after: After = .nothing;
    var text = line;
    while (text.len > 0) {
        var end: usize = 1;
        switch (text[0]) {
            '0'...'9' => {
                after = .nothing;
                end = number_end(text);
                try write_style(gpa, out, "\x1b[33m", text[0..end]);
            },
            '`', '"', '\'' => {
                after = .nothing;
                end = try write_string(gpa, out, text);
            },
            '/' => {
                after = .nothing;
                end = comment_end(text);
                if (end == 1) {
                    try out.append(gpa, '/');
                } else {
                    try write_style(gpa, out, "\x1b[2m", text[0..end]);
                }
            },
            '{', '}' => {
                if (after != .import) {
                    after = .nothing;
                }
                try out.append(gpa, text[0]);
            },
            '[', ']' => {
                after = .nothing;
                try out.append(gpa, text[0]);
            },
            ';' => {
                after = .nothing;
                try write_style(gpa, out, "\x1b[2m", ";");
            },
            '.' => {
                after = .nothing;
                end = method_end(text);
                if (end == 1) {
                    try out.append(gpa, '.');
                } else {
                    try write_style(gpa, out, "\x1b[3m\x1b[1m", text[0..end]);
                }
            },
            '<' => {
                after = .nothing;
                try write_style(gpa, out, "", "<");
            },
            else => |byte| {
                if (starts_identifier(byte)) {
                    end = identifier_end(text, 1);
                    try write_word(gpa, out, text, end, &after);
                } else {
                    try out.append(gpa, byte);
                }
            },
        }
        text = text[end..];
    }
}

//
// Writes the word that ends at `end` of `text`, by what the keyword before it says.
//
pub fn write_word(
    gpa: Allocator,
    out: *ArrayList(u8),
    text: []const u8,
    end: usize,
    after: *After,
) Allocator.Error!void {
    const word = text[0..end];
    if (keyword_color(word)) |color| {
        after.* = after_keyword(word) orelse after.*;
        return write_style(gpa, out, color, word);
    }
    switch (after.*) {
        .nothing => {},
        .new => {
            after.* = .nothing;
            if (end < text.len and text[end] == '(') {
                return write_style(gpa, out, "\x1b[1m", word);
            }
        },
        .type_name => {
            after.* = .nothing;
            return write_style(gpa, out, "\x1b[1m\x1b[34m", word);
        },
        .import => {
            if (std.mem.eql(u8, word, "from")) {
                after.* = .nothing;
                return write_style(gpa, out, "\x1b[35m", word);
            }
        },
    }
    try out.appendSlice(gpa, word);
}

//
// The index after the number `text` starts with.
//
pub fn number_end(text: []const u8) usize {
    var index: usize = 1;
    if (text.len > 1 and text[0] == '0' and (text[1] == 'x' or text[1] == 'X')) {
        index = 2;
        while (index < text.len and (std.ascii.isHex(text[index]) or text[index] == '_')) {
            index += 1;
        }
    } else {
        index = std.mem.findNonePos(u8, text, 1, "0123456789.eExXbBoO_") orelse text.len;
    }
    if (index < text.len and text[index] == 'n') {
        index += 1;
    }
    return index;
}

//
// The index after the comment `text` starts with, or 1 when it starts with none that ends before
// the last byte.
//
pub fn comment_end(text: []const u8) usize {
    if (std.mem.startsWith(u8, text, "//")) {
        return text.len;
    }
    if (!std.mem.startsWith(u8, text, "/*")) {
        return 1;
    }
    const close = std.mem.findPos(u8, text, 2, "*/") orelse return 1;
    if (close + 2 >= text.len) {
        return 1;
    }
    return close + 2;
}

//
// The index after a method's name when `text` starts with one that is called, else 1.
//
pub fn method_end(text: []const u8) usize {
    if (text.len < 2 or !(starts_identifier(text[1]) or text[1] == '#')) {
        return 1;
    }
    const end = identifier_end(text, 2);
    if (end < text.len and text[end] == '(') {
        return end;
    }
    return 1;
}

//
// Writes the string `text` starts with, the code in a template's `${}` as code, and returns the
// index after it.
//
pub fn write_string(
    gpa: Allocator,
    out: *ArrayList(u8),
    text: []const u8,
) Allocator.Error!usize {
    const quote = text[0];
    var start: usize = 0;
    var index: usize = 1;
    while (index < text.len and text[index] != quote) {
        if (quote == '`' and std.mem.startsWith(u8, text[index..], "${")) {
            const code = index + 2;
            const close = substitution_end(text, code);
            try write_style(gpa, out, "\x1b[32m", text[start..index]);
            try out.appendSlice(gpa, "${");
            try write_highlighted(gpa, out, text[code..close]);
            index = close;
            if (index < text.len) {
                try out.append(gpa, '}');
                index += 1;
            }
            start = index;
            continue;
        }
        if (index + 1 < text.len and text[index] == '\\') {
            index += 1;
        }
        index += 1;
    }
    index = @min(index + 1, text.len);
    try write_style(gpa, out, "\x1b[32m", text[start..index]);
    return index;
}

//
// The index of the `}` that ends the code at `start`, or the text's length.
//
pub fn substitution_end(text: []const u8, start: usize) usize {
    var index = start;
    while (index < text.len and text[index] != '}') : (index += 1) {
        if (index + 1 < text.len and text[index] == '\\') {
            index += 1;
        }
    }
    return @min(index, text.len);
}
