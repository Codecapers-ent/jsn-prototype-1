//
// Built-in area: Intl, locale data (UTS #35). Looks up the generated tables of
// intl-locale-table.zig: the aliases that canonicalization replaces, the likely subtags that
// Intl.Locale's maximize and minimize add and remove, and the facts Intl.Locale's getters report
// for a region, a language or a script. It works on ASCII codes and knows nothing of the runtime,
// so the language tag code, the Intl.Locale built-ins and the tests share it.
//
// The table encodes a language as its letters in base 27, a region as its letters in base 27 or
// 1000 and its number, and a script as its index in the table's script list plus one. A Base
// holds the three as text, the way tags carry them.
//

const std = @import("std");
const table = @import("intl-locale-table.zig");

pub const Text = table.Text;
pub const RegionFacts = table.RegionFacts;

//
// The language, script and region of a tag, as text in their canonical case. An empty script or
// region is absent. The language may be "und".
//
pub const Base = struct {
    language_buffer: [8]u8 = undefined,
    language_length: u8 = 0,
    script_buffer: [4]u8 = undefined,
    script_length: u8 = 0,
    region_buffer: [3]u8 = undefined,
    region_length: u8 = 0,

    pub fn init(language_text: []const u8, script_text: []const u8, region_text: []const u8) Base {
        var base: Base = .{};
        base.set_language(language_text);
        base.set_script(script_text);
        base.set_region(region_text);
        return base;
    }

    pub fn language(base: *const Base) []const u8 {
        return base.language_buffer[0..base.language_length];
    }

    pub fn script(base: *const Base) []const u8 {
        return base.script_buffer[0..base.script_length];
    }

    pub fn region(base: *const Base) []const u8 {
        return base.region_buffer[0..base.region_length];
    }

    pub fn set_language(base: *Base, text: []const u8) void {
        const length = @min(text.len, base.language_buffer.len);
        for (text[0..length], 0..) |byte, index| base.language_buffer[index] = std.ascii.toLower(byte);
        base.language_length = @intCast(length);
    }

    pub fn set_script(base: *Base, text: []const u8) void {
        const length = @min(text.len, base.script_buffer.len);
        for (text[0..length], 0..) |byte, index| {
            base.script_buffer[index] = if (index == 0) std.ascii.toUpper(byte) else std.ascii.toLower(byte);
        }
        base.script_length = @intCast(length);
    }

    pub fn set_region(base: *Base, text: []const u8) void {
        const length = @min(text.len, base.region_buffer.len);
        for (text[0..length], 0..) |byte, index| base.region_buffer[index] = std.ascii.toUpper(byte);
        base.region_length = @intCast(length);
    }

    pub fn eql(left: *const Base, right: *const Base) bool {
        return std.mem.eql(u8, left.language(), right.language()) and
            std.mem.eql(u8, left.script(), right.script()) and
            std.mem.eql(u8, left.region(), right.region());
    }

    //
    // Writes the base as a tag: language, then script and region when present.
    //
    pub fn write(base: *const Base, writer: *std.Io.Writer) std.Io.Writer.Error!void {
        try writer.writeAll(base.language());
        if (base.script_length > 0) {
            try writer.writeByte('-');
            try writer.writeAll(base.script());
        }
        if (base.region_length > 0) {
            try writer.writeByte('-');
            try writer.writeAll(base.region());
        }
    }
};

//
// The code of a language of two or three letters, 0 for "und", or null for any other.
//
pub fn encode_language(text: []const u8) ?u16 {
    if (std.ascii.eqlIgnoreCase(text, "und")) return 0;
    if (text.len < 2 or text.len > 3) return null;
    var code: u16 = 0;
    for (text) |byte| {
        if (!std.ascii.isAlphabetic(byte)) return null;
        code = code * 27 + (std.ascii.toLower(byte) - 'a' + 1);
    }
    return code;
}

pub fn decode_language(code: u16, buffer: *[3]u8) []const u8 {
    if (code == 0) {
        buffer.* = "und".*;
        return buffer;
    }
    var digits: [3]u8 = undefined;
    var count: usize = 0;
    var rest = code;
    while (rest > 0) : (rest /= 27) {
        digits[count] = @intCast('a' + rest % 27 - 1);
        count += 1;
    }
    for (0..count) |index| buffer[index] = digits[count - 1 - index];
    return buffer[0..count];
}

//
// The code of a region of two letters or three digits, or null.
//
pub fn encode_region(text: []const u8) ?u16 {
    if (text.len == 3) {
        const number = std.fmt.parseInt(u16, text, 10) catch return null;
        return 1000 + number;
    }
    if (text.len != 2) return null;
    var code: u16 = 0;
    for (text) |byte| {
        if (!std.ascii.isAlphabetic(byte)) return null;
        code = code * 27 + (std.ascii.toUpper(byte) - 'A' + 1);
    }
    return code;
}

pub fn decode_region(code: u16, buffer: *[3]u8) []const u8 {
    if (code >= 1000) {
        return std.fmt.bufPrint(buffer, "{d:0>3}", .{code - 1000}) catch unreachable;
    }
    buffer[0] = @intCast('A' + code / 27 - 1);
    buffer[1] = @intCast('A' + code % 27 - 1);
    return buffer[0..2];
}

//
// The index of a script in the table, plus one, or null for a script the table does not know.
//
pub fn encode_script(text: []const u8) ?u8 {
    if (text.len != 4) return null;
    var titled: [4]u8 = undefined;
    for (text, 0..) |byte, index| titled[index] = if (index == 0) std.ascii.toUpper(byte) else std.ascii.toLower(byte);
    var low: usize = 0;
    var high: usize = table.scripts.len;
    while (low < high) {
        const middle = (low + high) / 2;
        switch (std.mem.order(u8, &table.scripts[middle], &titled)) {
            .eq => return @intCast(middle + 1),
            .lt => low = middle + 1,
            .gt => high = middle,
        }
    }
    return null;
}

pub fn decode_script(code: u8) []const u8 {
    if (code == 0) return "";
    return &table.scripts[code - 1];
}

fn find(comptime T: type, keys: []const T, key: T) ?usize {
    var low: usize = 0;
    var high: usize = keys.len;
    while (low < high) {
        const middle = (low + high) / 2;
        if (keys[middle] == key) return middle;
        if (keys[middle] < key) low = middle + 1 else high = middle;
    }
    return null;
}

//
// The packed key of a language, a script and a region.
//
fn packed_key(language: u16, script: u8, region: u16) u64 {
    return (@as(u64, language) << 32) | (@as(u64, script) << 16) | region;
}

//
// A language alias: the language, and the script and region it adds when the tag has none.
//
pub const LanguageAlias = struct { language: u16, script: u8, region: u16 };

pub fn language_alias(language: []const u8) ?LanguageAlias {
    const code = encode_language(language) orelse return null;
    if (code == 0) return null;
    const index = find(u16, &table.language_alias_keys, code) orelse return null;
    return .{
        .language = table.language_alias_languages[index],
        .script = table.language_alias_scripts[index],
        .region = table.language_alias_regions[index],
    };
}

//
// The language that replaces one canonicalization keeps alone but replaces when a subtag follows
// it (bh and tw), or null.
//
pub fn subtag_language_alias(language: []const u8) ?u16 {
    const code = encode_language(language) orelse return null;
    const index = find(u16, &table.subtag_language_alias_keys, code) orelse return null;
    return table.subtag_language_alias_languages[index];
}

//
// The sign language that sgn with a region becomes, or null.
//
pub fn sign_language(region: []const u8) ?u16 {
    const code = encode_region(region) orelse return null;
    const index = find(u16, &table.sign_language_regions, code) orelse return null;
    return table.sign_languages[index];
}

pub fn script_alias(script: []const u8) ?[]const u8 {
    for (&table.script_aliases) |*entry| {
        if (std.ascii.eqlIgnoreCase(&entry.from, script)) return &entry.to;
    }
    return null;
}

//
// The replacement of a retired region, given the tag's language and script: with more than one
// replacement, the likely region of the language and script when it is one of them, else the
// first.
//
pub fn region_alias(region: []const u8, language: []const u8, script: []const u8) ?u16 {
    const code = encode_region(region) orelse return null;
    const index = find(u16, &table.region_alias_keys, code) orelse return null;
    const targets = table.region_alias_targets[table.region_alias_firsts[index]..][0..table.region_alias_counts[index]];
    if (targets.len > 1) {
        if (likely_region(language, script)) |likely| {
            for (targets) |target| {
                if (target == likely) return target;
            }
        }
    }
    return targets[0];
}

fn likely_region(language: []const u8, script: []const u8) ?u16 {
    const maximized = maximize(Base.init(language, script, ""));
    if (maximized.region_length == 0) return null;
    return encode_region(maximized.region());
}

const Likely = struct { language: u16, script: u8, region: u16 };

fn lookup_likely(language: u16, script: u8, region: u16) ?Likely {
    if (script == 0 and region == 0 and language != 0) {
        if (find(u16, &table.likely_language_keys, language)) |index| {
            return .{ .language = language, .script = table.likely_language_scripts[index], .region = table.likely_language_regions[index] };
        }
    }
    const index = find(u64, &table.likely_other_keys, packed_key(language, script, region)) orelse return null;
    return .{
        .language = table.likely_other_languages[index],
        .script = table.likely_other_scripts[index],
        .region = table.likely_other_regions[index],
    };
}

//
// AddLikelySubtags as ICU does it: a tag with a language other than und, a script and a region is
// already maximal; otherwise the first of these keys the table has fills in what is missing, with
// the unknown script Zzzz and region ZZ counting as missing. A language other than und that the
// table does not know leaves the tag as it is.
//
pub fn maximize(base: Base) Base {
    return add_likely_subtags(base) orelse base;
}

//
// AddLikelySubtags, or null when the table has no entry for the tag.
//
fn add_likely_subtags(base: Base) ?Base {
    const is_und = std.mem.eql(u8, base.language(), "und");
    if (!is_und and base.script_length > 0 and base.region_length > 0) return base;
    const language = encode_language(base.language()) orelse return null;
    const script_text = if (std.mem.eql(u8, base.script(), "Zzzz")) "" else base.script();
    const region_text = if (std.mem.eql(u8, base.region(), "ZZ")) "" else base.region();
    const script: u8 = if (script_text.len == 0) 0 else encode_script(script_text) orelse 255;
    const region: u16 = if (region_text.len == 0) 0 else encode_region(region_text) orelse 0xffff;
    const und_order = [_][2]bool{ .{ true, true }, .{ true, false }, .{ false, true }, .{ false, false } };
    const language_order = [_][2]bool{ .{ true, true }, .{ false, true }, .{ true, false }, .{ false, false } };
    const order = if (is_und) und_order else language_order;
    for (order) |use| {
        const look_script: u8 = if (use[0]) script else 0;
        const look_region: u16 = if (use[1]) region else 0;
        if (look_script == 255 or look_region == 0xffff) continue;
        const found = lookup_likely(language, look_script, look_region) orelse continue;
        var result: Base = .{};
        var buffer: [3]u8 = undefined;
        result.set_language(decode_language(found.language, &buffer));
        result.set_script(if (script_text.len > 0) script_text else decode_script(found.script));
        var region_buffer: [3]u8 = undefined;
        result.set_region(if (region_text.len > 0) region_text else if (found.region == 0) "" else decode_region(found.region, &region_buffer));
        return result;
    }
    return null;
}

//
// RemoveLikelySubtags, favouring the region as ICU does: the shortest of language,
// language-region and language-script whose likely subtags give the same maximal tag. The unknown
// script Zzzz and region ZZ count as missing. A tag the table has no entry for stays as it is.
//
pub fn minimize(base: Base) Base {
    var known = base;
    if (std.mem.eql(u8, known.script(), "Zzzz")) known.script_length = 0;
    if (std.mem.eql(u8, known.region(), "ZZ")) known.region_length = 0;
    const maximal = add_likely_subtags(known) orelse return base;
    const trials = [_]Base{
        Base.init(maximal.language(), "", ""),
        Base.init(maximal.language(), "", maximal.region()),
        Base.init(maximal.language(), maximal.script(), ""),
    };
    for (trials) |trial| {
        const trial_maximal = maximize(trial);
        if (trial_maximal.eql(&maximal)) return trial;
    }
    return maximal;
}

//
// The facts of a region, or of the world when the region is empty or unknown.
//
pub fn region_facts(region: []const u8) RegionFacts {
    const code = encode_region(region) orelse return table.world_facts;
    const index = find(u16, &table.region_fact_keys, code) orelse {
        return if (code == encode_region("001").?) table.world_facts else no_zone_facts();
    };
    return table.region_facts[index];
}

fn no_zone_facts() RegionFacts {
    var facts = table.world_facts;
    facts.time_zones = .{ .start = 0, .length = 0 };
    return facts;
}

//
// The text of a table entry: comma separated values.
//
pub fn text_of(text: Text) []const u8 {
    return table.text[text.start..][0..text.length];
}

//
// The hour cycles of a language in a region: an exception for the language in the region, else
// those of the region. The world (001, ZZ or no region) gives und h12 but every other language
// h23, as ICU does; scripts/gen-intl-locale.mjs checks the same rule.
//
pub fn hour_cycles(language: []const u8, region: []const u8) []const u8 {
    if (encode_language(language)) |language_code| {
        if (encode_region(region)) |region_code| {
            const key = @as(u32, language_code) << 16 | region_code;
            if (find(u32, &table.hour_cycle_exception_keys, key)) |index| {
                return text_of(table.hour_cycle_exceptions[index]);
            }
        }
    }
    const is_world = region.len == 0 or std.mem.eql(u8, region, "001") or std.mem.eql(u8, region, "ZZ");
    if (is_world and !std.mem.eql(u8, language, "und")) return "h23";
    return text_of(region_facts(region).hour_cycles);
}

//
// A numbering system or collation fact of a tag, as ICU finds it: with the likely script added,
// an exception for the language with that script and the region, then for the language with
// that script, then the language's own value when the script is its likely one, else root's.
//
fn language_fact(
    base: Base,
    default_keys: []const u16,
    defaults: []const Text,
    exception_keys: []const u64,
    exceptions: []const Text,
    root: []const u8,
) []const u8 {
    const language_code = encode_language(base.language()) orelse return root;
    const script_text = if (base.script_length > 0) base.script() else maximize(base).script();
    const likely_script = maximize(Base.init(base.language(), "", "")).script();
    const script_code = encode_script(script_text) orelse 0;
    if (base.region_length > 0 and (script_code != 0 or script_text.len == 0)) {
        if (encode_region(base.region())) |region_code| {
            if (find(u64, exception_keys, packed_key(language_code, script_code, region_code))) |index| {
                return text_of(exceptions[index]);
            }
        }
    }
    if (script_code != 0) {
        if (find(u64, exception_keys, packed_key(language_code, script_code, 0))) |index| {
            return text_of(exceptions[index]);
        }
    }
    if (script_text.len > 0 and !std.mem.eql(u8, script_text, likely_script)) return root;
    const index = find(u16, default_keys, language_code) orelse return root;
    return text_of(defaults[index]);
}

//
// The numbering systems of a tag's language, script and region.
//
pub fn numbering_systems(base: Base) []const u8 {
    return language_fact(base, &table.numbering_keys, &table.numbering_systems, &table.numbering_exception_keys, &table.numbering_exceptions, "latn");
}

//
// The collations of a tag's language, script and region.
//
pub fn collations(base: Base) []const u8 {
    return language_fact(base, &table.collation_keys, &table.collations, &table.collation_exception_keys, &table.collation_exceptions, "emoji,eor");
}

//
// Whether a script is written right to left.
//
pub fn is_right_to_left(script: []const u8) bool {
    const code = encode_script(script) orelse return false;
    return find(u8, &table.rtl_scripts, code) != null;
}

test {
    _ = @import("intl-locale-data.test.zig");
}
