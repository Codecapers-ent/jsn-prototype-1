//
// Built-in area: Intl, language tags (ECMA-402 6.2 and UTS #35). Checks that text is a
// structurally valid Unicode BCP 47 locale identifier and writes its canonical form: the case of
// each subtag, the variants in order, the extensions in order with the Unicode extension's
// keywords sorted, and the common aliases of languages, regions, variants and keyword values
// replaced (iw becomes he, en-BU becomes en-MM, ca-islamicc becomes ca-islamic-civil).
//
// It works on ASCII bytes and knows nothing of the runtime, so the Intl built-ins and their tests
// share it. jsn keeps no locale data beyond English, so the alias tables hold the replacements
// people meet in practice, not CLDR's whole list: a tag with an alias missing from them keeps
// that subtag as it was written.
//

const std = @import("std");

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
// Language aliases: deprecated codes and ISO 639-2 codes that have a two-letter form.
//
const language_aliases = [_]struct { []const u8, []const u8 }{
    .{ "iw", "he" },  .{ "in", "id" },  .{ "ji", "yi" },  .{ "jw", "jv" },  .{ "mo", "ro" },
    .{ "tl", "fil" }, .{ "sh", "sr-Latn" }, .{ "cmn", "zh" }, .{ "aar", "aa" }, .{ "eng", "en" },
    .{ "fra", "fr" }, .{ "fre", "fr" }, .{ "deu", "de" }, .{ "ger", "de" }, .{ "spa", "es" },
    .{ "por", "pt" }, .{ "rus", "ru" }, .{ "jpn", "ja" }, .{ "zho", "zh" }, .{ "chi", "zh" },
    .{ "ara", "ar" }, .{ "ita", "it" }, .{ "kor", "ko" }, .{ "hin", "hi" }, .{ "nld", "nl" },
    .{ "dut", "nl" }, .{ "swe", "sv" }, .{ "pol", "pl" }, .{ "tur", "tr" }, .{ "ell", "el" },
    .{ "gre", "el" }, .{ "heb", "he" }, .{ "dan", "da" }, .{ "fin", "fi" }, .{ "nor", "no" },
    .{ "ces", "cs" }, .{ "cze", "cs" }, .{ "hun", "hu" }, .{ "ukr", "uk" }, .{ "vie", "vi" },
    .{ "tha", "th" }, .{ "ind", "id" }, .{ "msa", "ms" }, .{ "may", "ms" }, .{ "fas", "fa" },
    .{ "per", "fa" }, .{ "ron", "ro" }, .{ "rum", "ro" }, .{ "bul", "bg" }, .{ "cat", "ca" },
    .{ "hrv", "hr" }, .{ "slk", "sk" }, .{ "slo", "sk" }, .{ "slv", "sl" }, .{ "srp", "sr" },
    .{ "lit", "lt" }, .{ "lav", "lv" }, .{ "est", "et" }, .{ "isl", "is" }, .{ "ice", "is" },
    .{ "gle", "ga" }, .{ "cym", "cy" }, .{ "wel", "cy" }, .{ "eus", "eu" }, .{ "baq", "eu" },
    .{ "glg", "gl" }, .{ "afr", "af" }, .{ "swa", "sw" }, .{ "ben", "bn" }, .{ "tam", "ta" },
    .{ "tel", "te" }, .{ "urd", "ur" }, .{ "kat", "ka" }, .{ "geo", "ka" }, .{ "hye", "hy" },
    .{ "arm", "hy" }, .{ "mkd", "mk" }, .{ "mac", "mk" }, .{ "sqi", "sq" }, .{ "alb", "sq" },
    .{ "mya", "my" }, .{ "bur", "my" }, .{ "khm", "km" }, .{ "lao", "lo" }, .{ "mon", "mn" },
    .{ "nep", "ne" }, .{ "sin", "si" }, .{ "kaz", "kk" }, .{ "uzb", "uz" }, .{ "aze", "az" },
    .{ "bel", "be" }, .{ "bos", "bs" }, .{ "lat", "la" }, .{ "epo", "eo" }, .{ "yid", "yi" },
};

//
// Region aliases: retired codes and the UN M.49 numbers of common countries.
//
const region_aliases = [_]struct { []const u8, []const u8 }{
    .{ "BU", "MM" },  .{ "CS", "RS" },  .{ "DD", "DE" },  .{ "FX", "FR" },  .{ "SU", "RU" },
    .{ "TP", "TL" },  .{ "UK", "GB" },  .{ "YD", "YE" },  .{ "YU", "RS" },  .{ "ZR", "CD" },
    .{ "840", "US" }, .{ "826", "GB" }, .{ "276", "DE" }, .{ "250", "FR" }, .{ "724", "ES" },
    .{ "380", "IT" }, .{ "392", "JP" }, .{ "156", "CN" }, .{ "356", "IN" }, .{ "076", "BR" },
    .{ "124", "CA" }, .{ "036", "AU" }, .{ "484", "MX" }, .{ "643", "RU" }, .{ "410", "KR" },
    .{ "528", "NL" }, .{ "752", "SE" }, .{ "756", "CH" }, .{ "040", "AT" }, .{ "056", "BE" },
    .{ "554", "NZ" }, .{ "372", "IE" }, .{ "620", "PT" }, .{ "616", "PL" }, .{ "792", "TR" },
};

//
// Variant aliases: a variant that UTS #35 folds into the language or an extension.
//
const variant_aliases = [_]struct { language: []const u8, variant: []const u8, language_to: []const u8 }{
    .{ .language = "hy", .variant = "arevela", .language_to = "hy" },
    .{ .language = "hy", .variant = "arevmda", .language_to = "hyw" },
};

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

fn lookup(comptime Table: anytype, key: []const u8) ?[]const u8 {
    for (Table) |entry| {
        if (std.ascii.eqlIgnoreCase(entry[0], key)) return entry[1];
    }
    return null;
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
    if (std.mem.eql(u8, lowered, "en-gb-oed") or std.mem.startsWith(u8, lowered, "sgn-")) {
        return error.Unsupported;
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
    var posix = false;
    for (tag.variants[0..tag.variant_count]) |variant| {
        var folded = false;
        for (variant_aliases) |alias| {
            if (std.mem.eql(u8, alias.language, language) and std.mem.eql(u8, alias.variant, variant)) {
                language = alias.language_to;
                folded = true;
            }
        }
        if (std.mem.eql(u8, variant, "posix")) {
            posix = true;
            folded = true;
        }
        if (!folded) {
            variants[variant_count] = variant;
            variant_count += 1;
        }
    }
    if (lookup(language_aliases, language)) |replacement| {
        const dash = std.mem.indexOfScalar(u8, replacement, '-');
        if (dash) |position| {
            language = replacement[0..position];
            if (script.len == 0) script = replacement[position + 1 ..];
        } else {
            language = replacement;
        }
    }
    if (lookup(region_aliases, region)) |replacement| {
        region = replacement;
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
