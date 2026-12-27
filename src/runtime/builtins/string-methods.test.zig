//
// Tests of string-methods.zig.
//

const std = @import("std");
const string_methods = @import("string-methods.zig");

const testing = std.testing;

test "code_point_of pairs surrogates and marks lone ones" {
    const pair = [_]u16{ 0xD83D, 0xDE00, 'a' };
    const found = string_methods.code_point_of(&pair, 0);
    try testing.expectEqual(@as(u21, 0x1F600), found.code_point);
    try testing.expectEqual(@as(u2, 2), found.count);
    try testing.expect(!found.unpaired);
    const trail = string_methods.code_point_of(&pair, 1);
    try testing.expect(trail.unpaired);
    try testing.expectEqual(@as(u21, 0xDE00), trail.code_point);
    const plain = string_methods.code_point_of(&pair, 2);
    try testing.expectEqual(@as(u21, 'a'), plain.code_point);
    try testing.expect(!plain.unpaired);
    const lead_at_end = [_]u16{0xD800};
    try testing.expect(string_methods.code_point_of(&lead_at_end, 0).unpaired);
    const lead_then_letter = [_]u16{ 0xD800, 'x' };
    try testing.expect(string_methods.code_point_of(&lead_then_letter, 0).unpaired);
}

test "relative_index counts negatives from the end and clamps" {
    try testing.expectEqual(@as(usize, 3), string_methods.relative_index(-2, 5));
    try testing.expectEqual(@as(usize, 0), string_methods.relative_index(-9, 5));
    try testing.expectEqual(@as(usize, 5), string_methods.relative_index(9, 5));
    try testing.expectEqual(@as(usize, 2), string_methods.relative_index(2, 5));
    try testing.expectEqual(@as(usize, 5), string_methods.relative_index(std.math.inf(f64), 5));
}

test "clamp_index keeps an index within 0..length" {
    try testing.expectEqual(@as(usize, 0), string_methods.clamp_index(-1, 4));
    try testing.expectEqual(@as(usize, 4), string_methods.clamp_index(10, 4));
    try testing.expectEqual(@as(usize, 2), string_methods.clamp_index(2, 4));
}

test "index_of_units finds a needle from a position" {
    const haystack = [_]u16{ 'a', 'b', 'a', 'b' };
    const needle = [_]u16{ 'a', 'b' };
    try testing.expectEqual(@as(?usize, 0), string_methods.index_of_units(&haystack, &needle, 0));
    try testing.expectEqual(@as(?usize, 2), string_methods.index_of_units(&haystack, &needle, 1));
    try testing.expectEqual(@as(?usize, null), string_methods.index_of_units(&haystack, &needle, 3));
    try testing.expectEqual(@as(?usize, 4), string_methods.index_of_units(&haystack, &.{}, 4));
    try testing.expectEqual(@as(?usize, null), string_methods.index_of_units(&haystack, &.{}, 5));
}

test "is_trimmed knows white space and line terminators" {
    try testing.expect(string_methods.is_trimmed(' '));
    try testing.expect(string_methods.is_trimmed('\n'));
    try testing.expect(string_methods.is_trimmed(0xFEFF));
    try testing.expect(string_methods.is_trimmed(0x2029));
    try testing.expect(!string_methods.is_trimmed('a'));
    try testing.expect(!string_methods.is_trimmed(0x200B));
}

test "final_sigma picks the word-final form only after a letter at a word end" {
    const word = [_]u16{ 'O', 0x3A3 };
    try testing.expectEqual(@as(u21, 0x3C2), string_methods.final_sigma(&word, 1));
    const inner = [_]u16{ 'O', 0x3A3, 'A' };
    try testing.expectEqual(@as(u21, 0x3C3), string_methods.final_sigma(&inner, 1));
    const alone = [_]u16{0x3A3};
    try testing.expectEqual(@as(u21, 0x3C3), string_methods.final_sigma(&alone, 0));
}

test "is_cased_letter covers Latin, Greek and Cyrillic letters" {
    try testing.expect(string_methods.is_cased_letter('q'));
    try testing.expect(string_methods.is_cased_letter(0x3A9));
    try testing.expect(string_methods.is_cased_letter(0x416));
    try testing.expect(!string_methods.is_cased_letter(' '));
}

fn expect_normalized(input: []const u16, compatibility: bool, compose: bool, expected: []const u16) !void {
    const result = try string_methods.normalize_units(testing.allocator, input, compatibility, compose);
    defer testing.allocator.free(result);
    try testing.expectEqualSlices(u16, expected, result);
}

test "normalize_units decomposes, orders and composes" {
    // é and e + U+0301.
    try expect_normalized(&.{0xE9}, false, false, &.{ 'e', 0x301 });
    try expect_normalized(&.{ 'e', 0x301 }, false, true, &.{0xE9});
    // Canonical ordering: dot below (220) moves before acute (230); then ḍ composes and keeps the acute.
    try expect_normalized(&.{ 'd', 0x301, 0x323 }, false, false, &.{ 'd', 0x323, 0x301 });
    try expect_normalized(&.{ 'd', 0x301, 0x323 }, false, true, &.{ 0x1E0D, 0x301 });
    // Compatibility: ﬁ -> fi, ① -> 1; canonical forms keep them.
    try expect_normalized(&.{ 0xFB01, 0x2460 }, true, true, &.{ 'f', 'i', '1' });
    try expect_normalized(&.{0xFB01}, false, true, &.{0xFB01});
    // Exclusion: U+0958 stays decomposed under NFC.
    try expect_normalized(&.{0x958}, false, true, &.{ 0x915, 0x93C });
    // Singleton: Ohm sign becomes omega.
    try expect_normalized(&.{0x2126}, false, true, &.{0x3A9});
    // Lone surrogates and astral code points pass through.
    try expect_normalized(&.{ 0xD800, 0xD83D, 0xDE00 }, true, true, &.{ 0xD800, 0xD83D, 0xDE00 });
    try expect_normalized(&.{}, false, true, &.{});
    // Astral decomposition: U+1D15E musical half note.
    try expect_normalized(&.{ 0xD834, 0xDD5E }, false, false, &.{ 0xD834, 0xDD57, 0xD834, 0xDD65 });
}

test "normalize_units handles Hangul algorithmically" {
    try expect_normalized(&.{0xD55C}, false, false, &.{ 0x1112, 0x1161, 0x11AB });
    try expect_normalized(&.{0xAC00}, false, false, &.{ 0x1100, 0x1161 });
    try expect_normalized(&.{ 0x1112, 0x1161, 0x11AB }, false, true, &.{0xD55C});
    // A trailing jamo after an LVT syllable does not combine.
    try expect_normalized(&.{ 0xD55C, 0x11AB }, false, true, &.{ 0xD55C, 0x11AB });
}

test "compose_canonically blocks and skips leading non-starters" {
    // A starter between blocks: a + b + U+0301 keeps the acute on b? b has no acute composite.
    try expect_normalized(&.{ 0x301, 'a' }, false, true, &.{ 0x301, 'a' });
    // Same class blocks the second mark: a + U+0301 + U+0300 -> á + U+0300.
    try expect_normalized(&.{ 'a', 0x301, 0x300 }, false, true, &.{ 0xE1, 0x300 });
    try testing.expectEqual(@as(usize, 0), string_methods.compose_canonically(&.{}));
    try testing.expectEqual(@as(u8, 0), string_methods.combining_class('a'));
    try testing.expect(string_methods.combining_class(0x301) > string_methods.combining_class(0x323));
    try testing.expectEqual(@as(?u21, null), string_methods.compose_pair('q', 0x301));
}

const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

test "String.prototype methods through the runtime" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const t = test_runtime.text;
    const n = test_runtime.number;
    const call = test_runtime.call;
    const s = t(rt, "Hello, World");
    const P = "String.prototype.";
    try test_runtime.expect_text(rt, call(rt, P ++ "at", s, &.{n(-1)}), "d");
    try test_runtime.expect_value(call(rt, P ++ "at", s, &.{n(99)}), value_module.undefined_value);
    try test_runtime.expect_text(rt, call(rt, P ++ "charAt", s, &.{n(1)}), "e");
    try test_runtime.expect_text(rt, call(rt, P ++ "charAt", s, &.{n(99)}), "");
    try test_runtime.expect_number(call(rt, P ++ "charCodeAt", s, &.{n(0)}), 72);
    try test_runtime.expect_number(call(rt, P ++ "codePointAt", t(rt, "A"), &.{}), 65);
    try test_runtime.expect_value(call(rt, P ++ "codePointAt", s, &.{n(-1)}), value_module.undefined_value);
    try test_runtime.expect_text(rt, call(rt, P ++ "concat", s, &.{ t(rt, "!"), n(1) }), "Hello, World!1");
    try test_runtime.expect_value(call(rt, P ++ "endsWith", s, &.{t(rt, "World")}), value_module.true_value);
    try test_runtime.expect_value(call(rt, P ++ "endsWith", s, &.{ t(rt, "Hello"), n(5) }), value_module.true_value);
    try test_runtime.expect_value(call(rt, P ++ "startsWith", s, &.{ t(rt, "World"), n(7) }), value_module.true_value);
    try test_runtime.expect_value(call(rt, P ++ "includes", s, &.{t(rt, "lo, ")}), value_module.true_value);
    try test_runtime.expect_number(call(rt, P ++ "indexOf", s, &.{t(rt, "o")}), 4);
    try test_runtime.expect_number(call(rt, P ++ "indexOf", s, &.{ t(rt, "o"), n(5) }), 8);
    try test_runtime.expect_number(call(rt, P ++ "lastIndexOf", s, &.{t(rt, "o")}), 8);
    try test_runtime.expect_number(call(rt, P ++ "lastIndexOf", s, &.{ t(rt, "o"), n(5) }), 4);
    try test_runtime.expect_number(call(rt, P ++ "lastIndexOf", s, &.{t(rt, "zz")}), -1);
    try test_runtime.expect_number(call(rt, P ++ "localeCompare", t(rt, "a"), &.{t(rt, "b")}), -1);
    try test_runtime.expect_number(call(rt, P ++ "localeCompare", t(rt, "b"), &.{t(rt, "a")}), 1);
    try test_runtime.expect_number(call(rt, P ++ "localeCompare", t(rt, "a"), &.{t(rt, "a")}), 0);
    try test_runtime.expect_text(rt, call(rt, P ++ "padEnd", t(rt, "ab"), &.{ n(5), t(rt, "xy") }), "abxyx");
    try test_runtime.expect_text(rt, call(rt, P ++ "padStart", t(rt, "ab"), &.{n(4)}), "  ab");
    try test_runtime.expect_text(rt, call(rt, P ++ "padStart", t(rt, "ab"), &.{ n(4), t(rt, "") }), "ab");
    try test_runtime.expect_text(rt, call(rt, P ++ "repeat", t(rt, "ab"), &.{n(3)}), "ababab");
    try test_runtime.expect_thrown(rt, call(rt, P ++ "repeat", t(rt, "ab"), &.{n(-1)}), "RangeError");
    try test_runtime.expect_text(rt, call(rt, P ++ "replace", s, &.{ t(rt, "o"), t(rt, "[$&]") }), "Hell[o], World");
    try test_runtime.expect_text(rt, call(rt, P ++ "replaceAll", s, &.{ t(rt, "o"), t(rt, "0") }), "Hell0, W0rld");
    try test_runtime.expect_text(rt, call(rt, P ++ "replace", s, &.{ t(rt, "W"), t(rt, "$`|$'|$$") }), "Hello, Hello, |orld|$orld");
    try test_runtime.expect_text(rt, call(rt, P ++ "slice", s, &.{ n(-5), n(-1) }), "Worl");
    try test_runtime.expect_text(rt, call(rt, P ++ "substring", s, &.{ n(5), n(0) }), "Hello");
    try test_runtime.expect_text(rt, call(rt, P ++ "substr", s, &.{ n(-5), n(3) }), "Wor");
    try test_runtime.expect_text(rt, call(rt, P ++ "toLowerCase", s, &.{}), "hello, world");
    try test_runtime.expect_text(rt, call(rt, P ++ "toUpperCase", s, &.{}), "HELLO, WORLD");
    try test_runtime.expect_text(rt, call(rt, P ++ "toLocaleLowerCase", s, &.{}), "hello, world");
    try test_runtime.expect_text(rt, call(rt, P ++ "toLocaleUpperCase", s, &.{}), "HELLO, WORLD");
    try test_runtime.expect_text(rt, call(rt, P ++ "trim", t(rt, " \t a \n"), &.{}), "a");
    try test_runtime.expect_text(rt, call(rt, P ++ "trimStart", t(rt, "  a "), &.{}), "a ");
    try test_runtime.expect_text(rt, call(rt, P ++ "trimEnd", t(rt, "  a "), &.{}), "  a");
    try test_runtime.expect_value(call(rt, P ++ "isWellFormed", s, &.{}), value_module.true_value);
    try test_runtime.expect_text(rt, call(rt, P ++ "toWellFormed", s, &.{}), "Hello, World");
    try test_runtime.expect_text(rt, call(rt, P ++ "normalize", s, &.{}), "Hello, World");
    try test_runtime.expect_thrown(rt, call(rt, P ++ "normalize", s, &.{t(rt, "X")}), "RangeError");
    try test_runtime.expect_thrown(rt, call(rt, P ++ "trim", value_module.undefined_value, &.{}), "TypeError");
    try test_runtime.expect_thrown(rt, call(rt, P ++ "includes", s, &.{try test_runtime.call_value(rt, "RegExp", value_module.undefined_value, &.{t(rt, "a")})}), "TypeError");
    try test_runtime.expect_number(call(rt, P ++ "search", s, &.{t(rt, "W.r")}), 7);
    try test_runtime.expect_text(rt, call(rt, "String.fromCodePoint", value_module.undefined_value, &.{ n(0x48), n(0x69) }), "Hi");
    try test_runtime.expect_thrown(rt, call(rt, "String.fromCodePoint", value_module.undefined_value, &.{n(-1)}), "RangeError");
    try test_runtime.expect_text(rt, call(rt, P ++ "anchor", t(rt, "x"), &.{t(rt, "a\"b")}), "<a name=\"a&quot;b\">x</a>");
    const html = [_][]const u8{ "big", "blink", "bold", "fixed", "italics", "small", "strike", "sub", "sup" };
    inline for (html) |name| {
        switch (call(rt, P ++ name, t(rt, "x"), &.{})) {
            .value => |value| try testing.expect(value_module.is_string(value)),
            .thrown => return error.TestUnexpectedThrow,
        }
    }
    try test_runtime.expect_text(rt, call(rt, P ++ "fontcolor", t(rt, "x"), &.{t(rt, "red")}), "<font color=\"red\">x</font>");
    try test_runtime.expect_text(rt, call(rt, P ++ "fontsize", t(rt, "x"), &.{n(7)}), "<font size=\"7\">x</font>");
    try test_runtime.expect_text(rt, call(rt, P ++ "link", t(rt, "x"), &.{t(rt, "u")}), "<a href=\"u\">x</a>");
}

test "String.prototype.split, match, matchAll and String.raw" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const t = test_runtime.text;
    const n = test_runtime.number;
    const call = test_runtime.call;
    const P = "String.prototype.";
    const parts = try test_runtime.call_value(rt, P ++ "split", t(rt, "a,b,,c"), &.{t(rt, ",")});
    try test_runtime.expect_text(rt, call(rt, "Array.prototype.join", parts, &.{t(rt, "|")}), "a|b||c");
    const limited = try test_runtime.call_value(rt, P ++ "split", t(rt, "a,b,c"), &.{ t(rt, ","), n(2) });
    try test_runtime.expect_text(rt, call(rt, "Array.prototype.join", limited, &.{t(rt, "|")}), "a|b");
    const letters = try test_runtime.call_value(rt, P ++ "split", t(rt, "abc"), &.{t(rt, "")});
    try test_runtime.expect_text(rt, call(rt, "Array.prototype.join", letters, &.{t(rt, "|")}), "a|b|c");
    const whole = try test_runtime.call_value(rt, P ++ "split", t(rt, "abc"), &.{});
    try test_runtime.expect_text(rt, call(rt, "Array.prototype.join", whole, &.{t(rt, "|")}), "abc");
    const none = try test_runtime.call_value(rt, P ++ "split", t(rt, "abc"), &.{ t(rt, "b"), n(0) });
    try test_runtime.expect_text(rt, call(rt, "Array.prototype.join", none, &.{t(rt, "|")}), "");
    const found = try test_runtime.call_value(rt, P ++ "match", t(rt, "a1b22"), &.{t(rt, "\\d+")});
    try test_runtime.expect_text(rt, call(rt, "Array.prototype.join", found, &.{t(rt, "|")}), "1");
    try test_runtime.expect_value(call(rt, P ++ "match", t(rt, "ab"), &.{t(rt, "z")}), value_module.null_value);
    const pattern = try test_runtime.call_value(rt, "RegExp", value_module.undefined_value, &.{ t(rt, "\\d"), t(rt, "g") });
    const iterator = try test_runtime.call_value(rt, P ++ "matchAll", t(rt, "a1b2"), &.{pattern});
    try testing.expect(value_module.is_object(iterator));
    const plain = try test_runtime.call_value(rt, "RegExp", value_module.undefined_value, &.{t(rt, "\\d")});
    try test_runtime.expect_thrown(rt, call(rt, P ++ "matchAll", t(rt, "a1"), &.{plain}), "TypeError");
    try test_runtime.expect_thrown(rt, call(rt, P ++ "replaceAll", t(rt, "a1"), &.{ plain, t(rt, "") }), "TypeError");
}

//
// Checks that a call returned the string of exactly these UTF-16 code units.
//
fn expect_units(rt: anytype, outcome: test_runtime.Outcome, units: []const u16) !void {
    var codes: [16]value_module.Value = undefined;
    for (units, 0..) |unit, index| codes[index] = test_runtime.number(@floatFromInt(unit));
    const expected = try test_runtime.call_value(rt, "String.fromCharCode", value_module.undefined_value, codes[0..units.len]);
    switch (outcome) {
        .value => |value| try test_runtime.expect_value(test_runtime.call(rt, "Object.is", value_module.undefined_value, &.{ value, expected }), value_module.true_value),
        .thrown => return error.TestUnexpectedThrow,
    }
}

test "String.raw, normalize forms, astral code points and final sigma" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const t = test_runtime.text;
    const n = test_runtime.number;
    const call = test_runtime.call;
    const undef = value_module.undefined_value;
    const P = "String.prototype.";
    const json = struct {
        fn parse(runtime: anytype, source: []const u8) !value_module.Value {
            return test_runtime.call_value(runtime, "JSON.parse", value_module.undefined_value, &.{test_runtime.text(runtime, source)});
        }
    }.parse;
    // String.raw interleaves the substitutions it has between the raw segments.
    try test_runtime.expect_text(rt, call(rt, "String.raw", undef, &.{ try json(rt, "{\"raw\":[\"a\",\"b\",\"c\"]}"), n(1), n(2) }), "a1b2c");
    try test_runtime.expect_text(rt, call(rt, "String.raw", undef, &.{try json(rt, "{\"raw\":[\"x\",\"y\"]}")}), "xy");
    try test_runtime.expect_text(rt, call(rt, "String.raw", undef, &.{try json(rt, "{\"raw\":{\"length\":0}}")}), "");
    try test_runtime.expect_text(rt, call(rt, "String.raw", undef, &.{ try json(rt, "{\"raw\":\"abc\"}"), t(rt, "-"), t(rt, "+") }), "a-b+c");
    try test_runtime.expect_thrown(rt, call(rt, "String.raw", undef, &.{}), "TypeError");
    try test_runtime.expect_thrown(rt, call(rt, "String.raw", undef, &.{try json(rt, "{}")}), "TypeError");
    // normalize in each form.
    const decomposed = try test_runtime.call_value(rt, "String.fromCharCode", undef, &.{ n('e'), n(0x301) });
    try expect_units(rt, call(rt, P ++ "normalize", t(rt, "\xe9"), &.{t(rt, "NFD")}), &.{ 'e', 0x301 });
    try test_runtime.expect_text(rt, call(rt, P ++ "normalize", decomposed, &.{t(rt, "NFC")}), "\xe9");
    try test_runtime.expect_text(rt, call(rt, P ++ "normalize", decomposed, &.{}), "\xe9");
    try test_runtime.expect_text(rt, call(rt, P ++ "normalize", t(rt, "\xaa"), &.{t(rt, "NFKC")}), "a");
    try expect_units(rt, call(rt, P ++ "normalize", t(rt, "\xbd"), &.{t(rt, "NFKD")}), &.{ '1', 0x2044, '2' });
    try expect_units(rt, call(rt, P ++ "normalize", t(rt, "\xe9"), &.{t(rt, "NFKD")}), &.{ 'e', 0x301 });
    try test_runtime.expect_text(rt, call(rt, P ++ "normalize", t(rt, "\xe9"), &.{t(rt, "NFC")}), "\xe9");
    // A code point above U+FFFF becomes a surrogate pair.
    try expect_units(rt, call(rt, "String.fromCodePoint", undef, &.{n(0x1F600)}), &.{ 0xD83D, 0xDE00 });
    // Capital sigma lowers to the final form only at the end of a word.
    const word = try test_runtime.call_value(rt, "String.fromCharCode", undef, &.{ n(0x391), n(0x3A3) });
    try expect_units(rt, call(rt, P ++ "toLowerCase", word, &.{}), &.{ 0x3B1, 0x3C2 });
    const inside = try test_runtime.call_value(rt, "String.fromCharCode", undef, &.{ n(0x391), n(0x3A3), n(0x391) });
    try expect_units(rt, call(rt, P ++ "toLowerCase", inside, &.{}), &.{ 0x3B1, 0x3C3, 0x3B1 });
    try expect_units(rt, call(rt, P ++ "toLowerCase", try test_runtime.call_value(rt, "String.fromCharCode", undef, &.{n(0x3A3)}), &.{}), &.{0x3C3});
    try test_runtime.expect_thrown(rt, call(rt, P ++ "padEnd", t(rt, "a"), &.{n(1e10)}), "RangeError");
}

test "String.prototype.replace with a function and literal dollars, includes of an object, matchAll of a string" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const t = test_runtime.text;
    const call = test_runtime.call;
    const undef = value_module.undefined_value;
    const P = "String.prototype.";
    const object = @import("../object.zig");
    const define = @import("define.zig");
    const of = test_runtime.lookup(rt, "Array.of");
    try test_runtime.expect_text(rt, call(rt, P ++ "replace", t(rt, "abc"), &.{ t(rt, "b"), t(rt, "$x") }), "a$xc");
    try test_runtime.expect_text(rt, call(rt, P ++ "replace", t(rt, "abc"), &.{ t(rt, "b"), t(rt, "$") }), "a$c");
    try test_runtime.expect_text(rt, call(rt, P ++ "replace", t(rt, "abcb"), &.{ t(rt, "b"), of }), "ab,1,abcbcb");
    try test_runtime.expect_text(rt, call(rt, P ++ "replaceAll", t(rt, "abcb"), &.{ t(rt, "b"), of }), "ab,1,abcbcb,3,abcb");
    try test_runtime.expect_text(rt, call(rt, P ++ "replace", t(rt, "abc"), &.{ t(rt, "z"), t(rt, "y") }), "abc");
    try test_runtime.expect_thrown(rt, call(rt, P ++ "replace", t(rt, "abc"), &.{ t(rt, "b"), test_runtime.lookup(rt, "BigInt") }), "SyntaxError");
    // An object without Symbol.match is searched for as its string.
    const plain = try test_runtime.call_value(rt, "JSON.parse", undef, &.{t(rt, "{}")});
    try test_runtime.expect_value(call(rt, P ++ "includes", t(rt, "abc[object Object]"), &.{plain}), value_module.true_value);
    // matchAll of a string makes a global RegExp of it.
    const iterator = try test_runtime.call_value(rt, P ++ "matchAll", t(rt, "a1b2"), &.{t(rt, "\\d")});
    const matches = try test_runtime.call_value(rt, "Array.from", undef, &.{iterator});
    try test_runtime.expect_number(test_runtime.outcome_of(rt, object.get_property(rt, matches, define.key_of(rt, "length"))), 2);
    // A RegExp-like argument with null flags is a TypeError.
    const like = try test_runtime.call_value(rt, "JSON.parse", undef, &.{t(rt, "{\"flags\":null}")});
    try object.set_property(rt, like, test_runtime.lookup(rt, "Symbol.match"), value_module.true_value);
    try test_runtime.expect_thrown(rt, call(rt, P ++ "matchAll", t(rt, "a"), &.{like}), "TypeError");
    // Splitting the empty string on a non-empty separator gives one empty string.
    const parts = try test_runtime.call_value(rt, P ++ "split", t(rt, ""), &.{t(rt, ",")});
    try test_runtime.expect_number(test_runtime.outcome_of(rt, object.get_property(rt, parts, define.key_of(rt, "length"))), 1);
}

test "String.prototype RegExp methods never look up a symbol method on a primitive argument" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const t = test_runtime.text;
    const call = test_runtime.call;
    const object = @import("../object.zig");
    const runtime_state = @import("../runtime-state.zig");
    const P = "String.prototype.";
    // Array.of on String.prototype's symbols would turn each result into an array.
    const of = test_runtime.lookup(rt, "Array.of");
    const prototype = runtime_state.intrinsic(rt, .string_prototype);
    for ([_]runtime_state.WellKnownSymbol{ .replace, .split, .match, .match_all, .search }) |which| {
        try object.set_property(rt, prototype, runtime_state.well_known_symbol_value(rt, which), of);
    }
    try test_runtime.expect_text(rt, call(rt, P ++ "replace", t(rt, "a1b1"), &.{ t(rt, "1"), t(rt, "X") }), "aXb1");
    try test_runtime.expect_text(rt, call(rt, P ++ "replaceAll", t(rt, "a1b1"), &.{ t(rt, "1"), t(rt, "X") }), "aXbX");
    try test_runtime.expect_text(rt, call(rt, "Array.prototype.join", try test_runtime.call_value(rt, P ++ "split", t(rt, "a,b"), &.{t(rt, ",")}), &.{t(rt, "|")}), "a|b");
    try test_runtime.expect_number(call(rt, P ++ "search", t(rt, "ab"), &.{t(rt, "b")}), 1);
    try test_runtime.expect_text(rt, call(rt, "Array.prototype.join", try test_runtime.call_value(rt, P ++ "match", t(rt, "ab"), &.{t(rt, "b")}), &.{}), "b");
    _ = try test_runtime.call_value(rt, P ++ "matchAll", t(rt, "ab"), &.{t(rt, "b")});
}
