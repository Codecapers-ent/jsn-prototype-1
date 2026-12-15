//
// Built-in area: Intl, language tags (ECMA-402 6.2 and UTS #35). Checks that text is a
// structurally valid Unicode BCP 47 locale identifier and writes its canonical form: the case of
// each subtag, the variants in order, the extensions in order with the Unicode extension's
// keywords sorted, and the aliases of languages, scripts, regions, variants and keyword values
// replaced (iw becomes he, en-BU becomes en-MM, ca-islamicc becomes ca-islamic-civil).
//
// It works on ASCII bytes and knows nothing of the runtime, so the Intl built-ins and their tests
// share it. The language, script and region aliases are CLDR's whole list, from the generated
// tables of intl-locale-data.zig; the variant and keyword aliases are the ones people meet.
//

const std = @import("std");
const locale_data = @import("intl-locale-data.zig");

const Allocator = std.mem.Allocator;

//
// Why a tag was refused. Both are V8's "Invalid language tag" error, which names the tag in
// lowercase for InvalidTag (a well formed start with a bad variant, extension or trailing hyphen)
// and as written for Unsupported (an empty subtag, an extended language, a subtag that fits no
// part of the start, a private use or irregular legacy tag).
//
pub const TagError = error{ InvalidTag, Unsupported, OutOfMemory };

//
// The most subtags a tag can have; a longer tag is refused as unsupported.
//
pub const max_subtags = 64;

//
// The longest tag text accepted.
//
pub const max_length = 512;

//
// A parsed tag: slices into the lowercased text it was parsed from.
//
pub const Tag = struct {
    language: []const u8 = "",
    script: []const u8 = "",
    region: []const u8 = "",
    variants: [max_subtags][]const u8 = undefined,
    variant_count: usize = 0,

    //
    // The extensions other than u and x, each its singleton followed by its subtags.
    //
    extensions: [max_subtags][]const []const u8 = undefined,
    extension_count: usize = 0,

    //
    // The Unicode extension's attributes and keywords: each keyword a key and its type subtags.
    //
    has_unicode: bool = false,
    attributes: [max_subtags][]const u8 = undefined,
    attribute_count: usize = 0,
    keywords: [max_subtags]Keyword = undefined,
    keyword_count: usize = 0,

    //
    // The private use subtags after x, without the x.
    //
    private_use: []const []const u8 = &.{},
};

//
// One keyword of the Unicode extension: its key and its type subtags (none for a bare key).
//
pub const Keyword = struct {
    key: []const u8,
    types: []const []const u8,
};

//
// Legacy tags that UTS #35 maps to a modern language as a whole.
//
const legacy_tags = [_]struct { []const u8, []const u8 }{
    .{ "art-lojban", "jbo" },    .{ "cel-gaulish", "xtg" }, .{ "zh-guoyu", "zh" },
    .{ "zh-hakka", "hak" },      .{ "zh-xiang", "hsn" },
};

//
// CLDR's aliases for variants (supplementalMetadata.xml). A variant that names a language with a
// language of its own becomes that language ("no-bokmal" is "nb"); a variant CLDR deprecated
// without a replacement is dropped, and aaland gives the region AX when there is none.
//
const language_variant_aliases = [_]struct { language: []const u8, variant: []const u8, language_to: []const u8 }{
    .{ .language = "hy", .variant = "arevmda", .language_to = "hyw" },
    .{ .language = "no", .variant = "bokmal", .language_to = "nb" },
    .{ .language = "no", .variant = "nynorsk", .language_to = "nn" },
    .{ .language = "aa", .variant = "saaho", .language_to = "ssy" },
    .{ .language = "zh", .variant = "hakka", .language_to = "hak" },
    .{ .language = "zh", .variant = "xiang", .language_to = "hsn" },
    .{ .language = "zh", .variant = "guoyu", .language_to = "zh" },
    .{ .language = "art", .variant = "lojban", .language_to = "jbo" },
};
const dropped_variants = [_][]const u8{ "arevmda", "arevela", "lojban", "saaho", "bokmal", "nynorsk", "hakka", "xiang" };
const renamed_variants = [_]struct { []const u8, []const u8 }{ .{ "heploc", "alalc97" }, .{ "polytoni", "polyton" } };

fn find_variant(variants: []const []const u8, name: []const u8) ?usize {
    for (variants, 0..) |variant, index| {
        if (std.mem.eql(u8, variant, name)) return index;
    }
    return null;
}

fn remove_variant(variants: *[max_subtags][]const u8, count: *usize, index: usize) void {
    std.mem.copyForwards([]const u8, variants[index .. count.* - 1], variants[index + 1 .. count.*]);
    count.* -= 1;
}

//
// Unicode extension type aliases, by key.
//
const type_aliases = [_]struct { key: []const u8, from: []const u8, to: []const u8 }{
    .{ .key = "ca", .from = "islamicc", .to = "islamic-civil" },
    .{ .key = "ca", .from = "ethiopic-amete-alem", .to = "ethioaa" },
    .{ .key = "ca", .from = "gregorian", .to = "gregory" },
    .{ .key = "ks", .from = "primary", .to = "level1" },
    .{ .key = "ks", .from = "tertiary", .to = "level3" },
    .{ .key = "ms", .from = "imperial", .to = "uksystem" },
    .{ .key = "kn", .from = "yes", .to = "true" },
    .{ .key = "kn", .from = "no", .to = "false" },
    .{ .key = "kb", .from = "yes", .to = "true" },
    .{ .key = "kb", .from = "no", .to = "false" },
    .{ .key = "kc", .from = "yes", .to = "true" },
    .{ .key = "kc", .from = "no", .to = "false" },
    .{ .key = "kh", .from = "yes", .to = "true" },
    .{ .key = "kh", .from = "no", .to = "false" },
    .{ .key = "kk", .from = "yes", .to = "true" },
    .{ .key = "kk", .from = "no", .to = "false" },
    .{ .key = "kf", .from = "yes", .to = "true" },
    .{ .key = "kf", .from = "no", .to = "false" },
};

fn is_alpha(text: []const u8) bool {
    for (text) |byte| {
        if (!std.ascii.isAlphabetic(byte)) return false;
    }
    return true;
}

fn is_digit(text: []const u8) bool {
    for (text) |byte| {
        if (!std.ascii.isDigit(byte)) return false;
    }
    return true;
}

fn is_alnum(text: []const u8) bool {
    for (text) |byte| {
        if (!std.ascii.isAlphanumeric(byte)) return false;
    }
    return true;
}

fn in_range(text: []const u8, low: usize, high: usize) bool {
    return text.len >= low and text.len <= high;
}

//
// unicode_language_subtag: 2 to 3 or 5 to 8 letters.
//
pub fn is_language_subtag(text: []const u8) bool {
    return is_alpha(text) and (in_range(text, 2, 3) or in_range(text, 5, 8));
}

//
// unicode_script_subtag: 4 letters.
//
pub fn is_script_subtag(text: []const u8) bool {
    return text.len == 4 and is_alpha(text);
}

//
// unicode_region_subtag: 2 letters or 3 digits.
//
pub fn is_region_subtag(text: []const u8) bool {
    return (text.len == 2 and is_alpha(text)) or (text.len == 3 and is_digit(text));
}

//
// unicode_variant_subtag: 5 to 8 letters or digits, or a digit and 3 letters or digits.
//
pub fn is_variant_subtag(text: []const u8) bool {
    if (!is_alnum(text)) return false;
    return in_range(text, 5, 8) or (text.len == 4 and std.ascii.isDigit(text[0]));
}

fn is_unicode_key(text: []const u8) bool {
    return text.len == 2 and std.ascii.isAlphanumeric(text[0]) and std.ascii.isAlphabetic(text[1]);
}

fn is_unicode_type(text: []const u8) bool {
    return in_range(text, 3, 8) and is_alnum(text);
}

fn is_transform_key(text: []const u8) bool {
    return text.len == 2 and std.ascii.isAlphabetic(text[0]) and std.ascii.isDigit(text[1]);
}

//
// Parses `lowered` (the tag in lowercase) into `tag`. `subtags` holds the split subtags and must
// outlive the tag.
//
pub fn parse(lowered: []const u8, subtags: *[max_subtags][]const u8, tag: *Tag) TagError!void {
    if (lowered.len == 0) return error.Unsupported;
    if (lowered.len >= 2 and lowered[lowered.len - 1] == '-' and lowered[lowered.len - 2] != '-') {
        return error.InvalidTag;
    }
    var count: usize = 0;
    var iterator = std.mem.splitScalar(u8, lowered, '-');
    while (iterator.next()) |part| {
        if (part.len == 0 or !is_alnum(part)) return error.Unsupported;
        if (count == max_subtags) return error.Unsupported;
        subtags[count] = part;
        count += 1;
    }
    const parts = subtags[0..count];
    if (!is_language_subtag(parts[0])) return error.Unsupported;
    tag.language = parts[0];
    var index: usize = 1;
    if (index < count and parts[index].len == 3 and is_alpha(parts[index])) {
        return error.Unsupported;
    }
    if (index < count and is_script_subtag(parts[index])) {
        tag.script = parts[index];
        index += 1;
    }
    if (index < count and is_region_subtag(parts[index])) {
        tag.region = parts[index];
        index += 1;
    }
    while (index < count and is_variant_subtag(parts[index])) : (index += 1) {
        for (tag.variants[0..tag.variant_count]) |seen| {
            if (std.mem.eql(u8, seen, parts[index])) return error.InvalidTag;
        }
        tag.variants[tag.variant_count] = parts[index];
        tag.variant_count += 1;
    }
    var singletons: [36]bool = @splat(false);
    const base_end = index;
    while (index < count) {
        const singleton = parts[index];
        if (singleton.len != 1) return if (index == base_end) error.Unsupported else error.InvalidTag;
        const letter = singleton[0];
        if (letter == 'x') {
            if (index + 1 == count) return error.InvalidTag;
            for (parts[index + 1 ..]) |part| {
                if (part.len > 8) return error.InvalidTag;
            }
            tag.private_use = parts[index + 1 ..];
            return;
        }
        const slot: usize = if (std.ascii.isDigit(letter)) letter - '0' else letter - 'a' + 10;
        if (singletons[slot]) return error.InvalidTag;
        singletons[slot] = true;
        const start = index;
        index += 1;
        if (letter == 'u') {
            index = try parse_unicode(parts, index, tag);
        } else if (letter == 't') {
            index = try parse_transformed(parts, index);
            tag.extensions[tag.extension_count] = parts[start..index];
            tag.extension_count += 1;
        } else {
            const first = index;
            while (index < count and parts[index].len >= 2 and parts[index].len <= 8) : (index += 1) {}
            if (index == first) return error.InvalidTag;
            tag.extensions[tag.extension_count] = parts[start..index];
            tag.extension_count += 1;
        }
    }
}

fn parse_unicode(parts: []const []const u8, start: usize, tag: *Tag) TagError!usize {
    var index = start;
    tag.has_unicode = true;
    while (index < parts.len and is_unicode_type(parts[index])) : (index += 1) {
        tag.attributes[tag.attribute_count] = parts[index];
        tag.attribute_count += 1;
    }
    while (index < parts.len and is_unicode_key(parts[index])) {
        const key = parts[index];
        index += 1;
        const first = index;
        while (index < parts.len and is_unicode_type(parts[index])) : (index += 1) {}
        tag.keywords[tag.keyword_count] = .{ .key = key, .types = parts[first..index] };
        tag.keyword_count += 1;
    }
    if (index == start) return error.InvalidTag;
    if (index < parts.len and parts[index].len != 1) return error.InvalidTag;
    return index;
}

fn parse_transformed(parts: []const []const u8, start: usize) TagError!usize {
    var index = start;
    if (index < parts.len and is_language_subtag(parts[index])) {
        index += 1;
        if (index < parts.len and is_script_subtag(parts[index])) index += 1;
        if (index < parts.len and is_region_subtag(parts[index])) index += 1;
        while (index < parts.len and is_variant_subtag(parts[index])) : (index += 1) {}
    }
    while (index < parts.len and is_transform_key(parts[index])) {
        index += 1;
        const first = index;
        while (index < parts.len and is_unicode_type(parts[index])) : (index += 1) {}
        if (index == first) return error.InvalidTag;
    }
    if (index == start) return error.InvalidTag;
    if (index < parts.len and parts[index].len != 1) return error.InvalidTag;
    return index;
}

fn less_text(_: void, left: []const u8, right: []const u8) bool {
    return std.mem.lessThan(u8, left, right);
}

fn less_keyword(_: void, left: Keyword, right: Keyword) bool {
    return std.mem.lessThan(u8, left.key, right.key);
}

fn less_extension(_: void, left: []const []const u8, right: []const []const u8) bool {
    return left[0][0] < right[0][0];
}

fn less_transform_field(_: void, left: []const []const u8, right: []const []const u8) bool {
    return std.mem.lessThan(u8, left[0], right[0]);
}

//
// Writes `text` with its first letter upper case and the rest lower case.
//
fn write_title(output: *std.ArrayList(u8), gpa: Allocator, text: []const u8) Allocator.Error!void {
    for (text, 0..) |byte, index| {
        try output.append(gpa, if (index == 0) std.ascii.toUpper(byte) else byte);
    }
}

fn write_upper(output: *std.ArrayList(u8), gpa: Allocator, text: []const u8) Allocator.Error!void {
    for (text) |byte| {
        try output.append(gpa, std.ascii.toUpper(byte));
    }
}

//
// Returns the canonical form of a keyword's type subtags joined by "-", after its alias, or ""
// for "true", which the canonical form leaves out.
//
fn keyword_type(key: []const u8, joined: []const u8) []const u8 {
    var result = joined;
    for (type_aliases) |entry| {
        if (std.mem.eql(u8, entry.key, key) and std.mem.eql(u8, entry.from, joined)) {
            result = entry.to;
        }
    }
    if (std.mem.eql(u8, result, "true")) return "";
    return result;
}

//
// CanonicalizeUnicodeLocaleId: returns the canonical form of `text`, owned by the caller.
//
pub fn canonicalize(gpa: Allocator, text: []const u8) TagError![]u8 {
    if (text.len > max_length) return error.Unsupported;
    var lowered_buffer: [max_length]u8 = undefined;
    for (text) |byte| {
        if (byte > 0x7f) return error.Unsupported;
    }
    const lowered = std.ascii.lowerString(&lowered_buffer, text);
    for (legacy_tags) |entry| {
        if (std.mem.eql(u8, entry[0], lowered)) return gpa.dupe(u8, entry[1]);
    }
    for ([_][]const u8{ "en-gb-oed", "sgn-be-fr", "sgn-be-nl", "sgn-ch-de" }) |irregular| {
        if (std.mem.eql(u8, lowered, irregular)) return error.Unsupported;
    }
    var subtags: [max_subtags][]const u8 = undefined;
    var tag: Tag = .{};
    try parse(lowered, &subtags, &tag);
    return write_canonical(gpa, &tag);
}

//
// Writes the canonical form of a parsed tag: aliases replaced, subtags in their case and order.
//
pub fn write_canonical(gpa: Allocator, tag: *Tag) Allocator.Error![]u8 {
    var output: std.ArrayList(u8) = .empty;
    errdefer output.deinit(gpa);
    var language = tag.language;
    var script = tag.script;
    var region = tag.region;
    var variants: [max_subtags][]const u8 = undefined;
    var variant_count: usize = 0;
    @memcpy(variants[0..tag.variant_count], tag.variants[0..tag.variant_count]);
    variant_count = tag.variant_count;
    // hepburn with heploc is alalc97; heploc alone is too.
    if (find_variant(variants[0..variant_count], "hepburn")) |hepburn| {
        if (find_variant(variants[0..variant_count], "heploc") != null) remove_variant(&variants, &variant_count, hepburn);
    }
    for (variants[0..variant_count]) |*variant| {
        for (renamed_variants) |entry| {
            if (std.mem.eql(u8, variant.*, entry[0])) variant.* = entry[1];
        }
    }
    folding: while (true) {
        for (language_variant_aliases) |alias| {
            if (!std.mem.eql(u8, alias.language, language)) continue;
            const index = find_variant(variants[0..variant_count], alias.variant) orelse continue;
            remove_variant(&variants, &variant_count, index);
            language = alias.language_to;
            continue :folding;
        }
        break;
    }
    if (find_variant(variants[0..variant_count], "aaland")) |index| {
        remove_variant(&variants, &variant_count, index);
        if (region.len == 0) region = "ax";
    }
    for (dropped_variants) |dropped| {
        while (find_variant(variants[0..variant_count], dropped)) |index| remove_variant(&variants, &variant_count, index);
    }
    // A renamed variant can repeat one already there.
    var unique: usize = 0;
    for (variants[0..variant_count]) |variant| {
        if (find_variant(variants[0..unique], variant) == null) {
            variants[unique] = variant;
            unique += 1;
        }
    }
    variant_count = unique;
    // posix alone becomes the keyword va-posix.
    var posix = false;
    if (variant_count == 1 and std.mem.eql(u8, variants[0], "posix")) {
        posix = true;
        variant_count = 0;
    }
    var language_buffer: [3]u8 = undefined;
    var region_buffer: [3]u8 = undefined;
    const has_more = script.len > 0 or region.len > 0 or tag.variant_count > 0 or tag.extension_count > 0 or
        tag.has_unicode or tag.private_use.len > 0;
    if (std.mem.eql(u8, language, "sgn") and region.len > 0) {
        if (locale_data.sign_language(region)) |sign| {
            language = locale_data.decode_language(sign, &language_buffer);
            region = "";
        }
    } else if (has_more) {
        if (locale_data.subtag_language_alias(language)) |replacement| {
            language = locale_data.decode_language(replacement, &language_buffer);
        }
    }
    if (locale_data.language_alias(language)) |alias| {
        language = locale_data.decode_language(alias.language, &language_buffer);
        if (script.len == 0) script = locale_data.decode_script(alias.script);
        if (region.len == 0 and alias.region != 0) region = locale_data.decode_region(alias.region, &region_buffer);
    }
    if (locale_data.script_alias(script)) |replacement| {
        script = replacement;
    }
    if (region.len > 0) {
        if (locale_data.region_alias(region, language, script)) |replacement| {
            region = locale_data.decode_region(replacement, &region_buffer);
        }
    }
    try output.appendSlice(gpa, language);
    if (script.len > 0) {
        try output.append(gpa, '-');
        try write_title(&output, gpa, script);
    }
    if (region.len > 0) {
        try output.append(gpa, '-');
        try write_upper(&output, gpa, region);
    }
    std.sort.insertion([]const u8, variants[0..variant_count], {}, less_text);
    for (variants[0..variant_count]) |variant| {
        try output.append(gpa, '-');
        try output.appendSlice(gpa, variant);
    }
    if (posix and !has_keyword(tag, "va")) {
        tag.keywords[tag.keyword_count] = .{ .key = "va", .types = &.{"posix"} };
        tag.keyword_count += 1;
        tag.has_unicode = true;
    }
    var extensions: [max_subtags + 1][]const []const u8 = undefined;
    var extension_count = tag.extension_count;
    @memcpy(extensions[0..extension_count], tag.extensions[0..extension_count]);
    const unicode_marker = [_][]const u8{"u"};
    if (tag.has_unicode) {
        extensions[extension_count] = &unicode_marker;
        extension_count += 1;
    }
    std.sort.insertion([]const []const u8, extensions[0..extension_count], {}, less_extension);
    for (extensions[0..extension_count]) |extension| {
        if (extension[0][0] == 'u') {
            try write_unicode_extension(&output, gpa, tag);
        } else if (extension[0][0] == 't') {
            try write_transformed_extension(&output, gpa, extension);
        } else {
            for (extension) |part| {
                try output.append(gpa, '-');
                try output.appendSlice(gpa, part);
            }
        }
    }
    if (tag.private_use.len > 0) {
        try output.appendSlice(gpa, "-x");
        for (tag.private_use) |part| {
            try output.append(gpa, '-');
            try output.appendSlice(gpa, part);
        }
    }
    return output.toOwnedSlice(gpa);
}

fn has_keyword(tag: *const Tag, key: []const u8) bool {
    for (tag.keywords[0..tag.keyword_count]) |keyword| {
        if (std.mem.eql(u8, keyword.key, key)) return true;
    }
    return false;
}

fn write_unicode_extension(output: *std.ArrayList(u8), gpa: Allocator, tag: *Tag) Allocator.Error!void {
    try output.appendSlice(gpa, "-u");
    const attributes = tag.attributes[0..tag.attribute_count];
    std.sort.insertion([]const u8, attributes, {}, less_text);
    for (attributes, 0..) |attribute, index| {
        if (index > 0 and std.mem.eql(u8, attributes[index - 1], attribute)) continue;
        try output.append(gpa, '-');
        try output.appendSlice(gpa, attribute);
    }
    const keywords = tag.keywords[0..tag.keyword_count];
    std.sort.insertion(Keyword, keywords, {}, less_keyword);
    for (keywords, 0..) |keyword, index| {
        if (index > 0 and std.mem.eql(u8, keywords[index - 1].key, keyword.key)) continue;
        try output.append(gpa, '-');
        try output.appendSlice(gpa, keyword.key);
        var joined_buffer: [max_length]u8 = undefined;
        var writer: std.Io.Writer = .fixed(&joined_buffer);
        for (keyword.types, 0..) |part, position| {
            if (position > 0) writer.writeByte('-') catch unreachable;
            writer.writeAll(part) catch unreachable;
        }
        const value = keyword_type(keyword.key, writer.buffered());
        if (value.len > 0) {
            try output.append(gpa, '-');
            try output.appendSlice(gpa, value);
        }
    }
}

fn write_transformed_extension(output: *std.ArrayList(u8), gpa: Allocator, extension: []const []const u8) Allocator.Error!void {
    try output.appendSlice(gpa, "-t");
    var index: usize = 1;
    while (index < extension.len and !is_transform_key(extension[index])) : (index += 1) {
        try output.append(gpa, '-');
        try output.appendSlice(gpa, extension[index]);
    }
    var fields: [max_subtags][]const []const u8 = undefined;
    var field_count: usize = 0;
    while (index < extension.len) {
        const first = index;
        index += 1;
        while (index < extension.len and !is_transform_key(extension[index])) : (index += 1) {}
        fields[field_count] = extension[first..index];
        field_count += 1;
    }
    std.sort.insertion([]const []const u8, fields[0..field_count], {}, less_transform_field);
    for (fields[0..field_count]) |field| {
        for (field) |part| {
            try output.append(gpa, '-');
            try output.appendSlice(gpa, part);
        }
    }
}

//
// Returns the part of a canonical tag before its first extension or private use: the language,
// script, region and variants.
//
pub fn base_name(canonical: []const u8) []const u8 {
    var iterator = std.mem.splitScalar(u8, canonical, '-');
    var end: usize = 0;
    var first = true;
    while (iterator.next()) |part| {
        if (!first and part.len == 1) break;
        end = if (first) part.len else end + 1 + part.len;
        first = false;
    }
    return canonical[0..end];
}

//
// Returns the type of `key` in a canonical tag's Unicode extension: "" for a key with no type
// (which means "true"), or null when the tag does not have the key.
//
pub fn unicode_keyword(canonical: []const u8, key: []const u8) ?[]const u8 {
    const private = std.mem.indexOf(u8, canonical, "-x-") orelse canonical.len;
    const marker = std.mem.indexOf(u8, canonical[0..private], "-u-") orelse return null;
    const rest = canonical[marker + 3 .. private];
    var iterator = std.mem.splitScalar(u8, rest, '-');
    var position: usize = 0;
    var start: ?usize = null;
    var end: usize = 0;
    while (iterator.next()) |part| {
        if (part.len == 1) break;
        if (part.len == 2) {
            if (start != null) break;
            if (std.mem.eql(u8, part, key)) {
                start = position + 3;
                end = position + 2;
            }
        } else if (start != null) {
            end = position + part.len;
        }
        position += part.len + 1;
    }
    const found = start orelse return null;
    if (end < found) return "";
    return rest[found..end];
}

test {
    _ = @import("intl-locale-tag.test.zig");
}
