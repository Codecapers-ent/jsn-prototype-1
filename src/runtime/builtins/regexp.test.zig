//
// Tests of regexp.zig.
//

const std = @import("std");
const define = @import("define.zig");
const object = @import("../object.zig");
const function = @import("../function.zig");
const gc = @import("../gc.zig");
const runtime_state = @import("../runtime-state.zig");
const regexp = @import("regexp.zig");
const array_module = @import("../array.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

test "RegExp constructor, getters, exec, test, toString and the symbol methods" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const t = test_runtime.text;
    const n = test_runtime.number;
    const call = test_runtime.call;
    const undef = value_module.undefined_value;
    const P = "RegExp.prototype.";
    const S = "String.prototype.";
    const global = try test_runtime.call_value(rt, "RegExp", undef, &.{ t(rt, "(?<d>\\d)(x)?"), t(rt, "dgimsy") });
    try test_runtime.expect_text(rt, test_runtime.call_getter(rt, P ++ "flags", global), "dgimsy");
    try test_runtime.expect_text(rt, test_runtime.call_getter(rt, P ++ "source", global), "(?<d>\\d)(x)?");
    inline for (.{ "hasIndices", "global", "ignoreCase", "multiline", "dotAll", "sticky" }) |name| {
        try test_runtime.expect_value(test_runtime.call_getter(rt, P ++ name, global), value_module.true_value);
    }
    try test_runtime.expect_value(test_runtime.call_getter(rt, P ++ "unicode", global), value_module.false_value);
    try test_runtime.expect_value(test_runtime.call_getter(rt, P ++ "global", test_runtime.lookup(rt, "RegExp.prototype")), undef);
    try test_runtime.expect_text(rt, test_runtime.call_getter(rt, P ++ "source", test_runtime.lookup(rt, "RegExp.prototype")), "(?:)");
    try test_runtime.expect_thrown(rt, test_runtime.call_getter(rt, P ++ "global", n(1)), "TypeError");
    try test_runtime.expect_text(rt, call(rt, P ++ "toString", global, &.{}), "/(?<d>\\d)(x)?/dgimsy");
    try test_runtime.expect_thrown(rt, call(rt, "RegExp", undef, &.{t(rt, "(")}), "SyntaxError");
    try test_runtime.expect_thrown(rt, call(rt, "RegExp", undef, &.{ t(rt, "a"), t(rt, "gg") }), "SyntaxError");
    const loose = try test_runtime.call_value(rt, "RegExp", undef, &.{ t(rt, "(?<d>\\d)(x)?"), t(rt, "dg") });
    const result = try test_runtime.call_value(rt, P ++ "exec", loose, &.{t(rt, "a1b2")});
    try std.testing.expect(value_module.is_object(result));
    try test_runtime.expect_value(call(rt, P ++ "test", loose, &.{t(rt, "a1b2")}), value_module.true_value);
    try test_runtime.expect_value(call(rt, P ++ "test", loose, &.{t(rt, "a1b2")}), value_module.false_value);
    try test_runtime.expect_value(call(rt, P ++ "exec", loose, &.{t(rt, "zz")}), value_module.null_value);
    try test_runtime.expect_text(rt, call(rt, S ++ "replace", t(rt, "a1b2"), &.{ loose, t(rt, "<$<d>$1$2$0>") }), "a<11$0>b<22$0>");
    try test_runtime.expect_text(rt, call(rt, S ++ "replace", t(rt, "a1b2"), &.{ loose, test_runtime.lookup(rt, "String") }), "a1b2");
    try test_runtime.expect_number(call(rt, S ++ "search", t(rt, "ab2"), &.{loose}), 2);
    const all = try test_runtime.call_value(rt, S ++ "match", t(rt, "a1b2"), &.{loose});
    try test_runtime.expect_text(rt, call(rt, "Array.prototype.join", all, &.{t(rt, "|")}), "1|2");
    const split_on = try test_runtime.call_value(rt, "RegExp", undef, &.{t(rt, "(,)")});
    const parts = try test_runtime.call_value(rt, S ++ "split", t(rt, "a,b"), &.{split_on});
    try test_runtime.expect_text(rt, call(rt, "Array.prototype.join", parts, &.{t(rt, "|")}), "a|,|b");
    const limited = try test_runtime.call_value(rt, S ++ "split", t(rt, "a,b"), &.{ split_on, n(1) });
    try test_runtime.expect_text(rt, call(rt, "Array.prototype.join", limited, &.{t(rt, "|")}), "a");
    const sticky = try test_runtime.call_value(rt, "RegExp", undef, &.{ t(rt, "b"), t(rt, "y") });
    try test_runtime.expect_value(call(rt, P ++ "test", sticky, &.{t(rt, "ab")}), value_module.false_value);
    const iterator = try test_runtime.call_value(rt, S ++ "matchAll", t(rt, "a1b2"), &.{loose});
    try std.testing.expect(value_module.is_object(iterator));
    try test_runtime.expect_text(rt, call(rt, "RegExp.escape", undef, &.{t(rt, "a.b*c")}), "\\x61\\.b\\*c");
    try test_runtime.expect_thrown(rt, call(rt, "RegExp.escape", undef, &.{n(1)}), "TypeError");
    try test_runtime.expect_thrown(rt, call(rt, P ++ "exec", n(1), &.{t(rt, "a")}), "TypeError");
}

test "[Symbol.matchAll] returns a RegExp String Iterator that matches lazily" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const t = test_runtime.text;
    const n = test_runtime.number;
    const undef = value_module.undefined_value;
    const native = struct {
        fn of(this: value_module.Value) define.NativeCall {
            return .{ .callee = undef, .this = this, .arguments = &.{}, .new_target = undef };
        }
    }.of;
    const global = try test_runtime.call_value(rt, "RegExp", undef, &.{ t(rt, "\\d*"), t(rt, "gu") });
    const matcher = try regexp.symbol_match_all(rt, &.{ .callee = undef, .this = global, .arguments = &.{t(rt, "a1")}, .new_target = undef });
    try test_runtime.expect_text(rt, test_runtime.call(rt, "Object.prototype.toString", matcher, &.{}), "[object RegExp String Iterator]");
    // "\d*" on "a1" matches "" at 0, then "1" at 1, then "" at 2, then nothing.
    const expected = [_][]const u8{ "", "1", "" };
    for (expected) |text| {
        const result = try regexp.regexp_string_iterator_next(rt, &native(matcher));
        const match = try object.get_property(rt, result, define.key_of(rt, "value"));
        try test_runtime.expect_text(rt, test_runtime.outcome_of(rt, object.get_property(rt, match, define.key_of(rt, "0"))), text);
    }
    for (0..2) |_| {
        const result = try regexp.regexp_string_iterator_next(rt, &native(matcher));
        try test_runtime.expect_value(test_runtime.outcome_of(rt, object.get_property(rt, result, define.key_of(rt, "done"))), value_module.true_value);
    }
    const once = try test_runtime.call_value(rt, "RegExp", undef, &.{t(rt, "\\d")});
    const single = try regexp.symbol_match_all(rt, &.{ .callee = undef, .this = once, .arguments = &.{t(rt, "1 2")}, .new_target = undef });
    const first = try regexp.regexp_string_iterator_next(rt, &native(single));
    try test_runtime.expect_value(test_runtime.outcome_of(rt, object.get_property(rt, first, define.key_of(rt, "done"))), value_module.false_value);
    const after = try regexp.regexp_string_iterator_next(rt, &native(single));
    try test_runtime.expect_value(test_runtime.outcome_of(rt, object.get_property(rt, after, define.key_of(rt, "done"))), value_module.true_value);
    try test_runtime.expect_thrown(rt, test_runtime.outcome_of(rt, regexp.regexp_string_iterator_next(rt, &native(n(1)))), "TypeError");
    try test_runtime.expect_thrown(rt, test_runtime.outcome_of(rt, regexp.regexp_string_iterator_next(rt, &native(global))), "TypeError");
}

fn join(rt: anytype, array: value_module.Value) test_runtime.Outcome {
    return test_runtime.call(rt, "Array.prototype.join", array, &.{test_runtime.text(rt, "|")});
}

test "RegExp of a RegExp or a RegExp-like object, compile and the source escapes" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const t = test_runtime.text;
    const n = test_runtime.number;
    const call = test_runtime.call;
    const undef = value_module.undefined_value;
    const P = "RegExp.prototype.";
    const global_a = try test_runtime.call_value(rt, "RegExp", undef, &.{ t(rt, "a"), t(rt, "g") });
    // RegExp(re) without new and without flags returns re itself; new RegExp(re) copies it.
    try test_runtime.expect_value(call(rt, "RegExp", undef, &.{global_a}), global_a);
    const copied = test_runtime.construct(rt, "RegExp", &.{global_a}).value;
    try std.testing.expect(copied != global_a);
    try test_runtime.expect_text(rt, call(rt, P ++ "toString", copied, &.{}), "/a/g");
    const reflagged = test_runtime.construct(rt, "RegExp", &.{ global_a, t(rt, "i") }).value;
    try test_runtime.expect_text(rt, call(rt, P ++ "toString", reflagged, &.{}), "/a/i");
    try test_runtime.expect_text(rt, call(rt, P ++ "toString", try test_runtime.call_value(rt, "RegExp", undef, &.{ global_a, t(rt, "y") }), &.{}), "/a/y");
    // An object whose Symbol.match is truthy gives its source and flags.
    const like = try test_runtime.call_value(rt, "JSON.parse", undef, &.{t(rt, "{\"source\":\"a+\",\"flags\":\"g\"}")});
    try object.set_property(rt, like, test_runtime.lookup(rt, "Symbol.match"), value_module.true_value);
    try test_runtime.expect_text(rt, call(rt, P ++ "toString", try test_runtime.call_value(rt, "RegExp", undef, &.{like}), &.{}), "/a+/g");
    try test_runtime.expect_text(rt, call(rt, P ++ "toString", test_runtime.construct(rt, "RegExp", &.{ like, t(rt, "i") }).value, &.{}), "/a+/i");
    // An object with no Symbol.match is not RegExp-like: its string is the pattern.
    const empty = try test_runtime.call_value(rt, "JSON.parse", undef, &.{t(rt, "{}")});
    try test_runtime.expect_text(rt, call(rt, P ++ "toString", try test_runtime.call_value(rt, "RegExp", undef, &.{empty}), &.{}), "/[object Object]/");
    // get RegExp[Symbol.species] returns this.
    var species: object.PropertyDescriptor = .{};
    try std.testing.expect(try object.get_own_property(rt, test_runtime.lookup(rt, "RegExp"), test_runtime.lookup(rt, "Symbol.species"), &species));
    try test_runtime.expect_value(test_runtime.outcome_of(rt, function.call(rt, species.getter, n(1), &.{})), n(1));
    // compile replaces the pattern and flags and resets lastIndex.
    const compiled = try test_runtime.call_value(rt, "RegExp", undef, &.{ t(rt, "x"), t(rt, "y") });
    try object.set_property(rt, compiled, define.key_of(rt, "lastIndex"), n(3));
    try test_runtime.expect_value(call(rt, P ++ "compile", compiled, &.{ t(rt, "b+"), t(rt, "g") }), compiled);
    try test_runtime.expect_text(rt, call(rt, P ++ "toString", compiled, &.{}), "/b+/g");
    try test_runtime.expect_number(test_runtime.outcome_of(rt, object.get_property(rt, compiled, define.key_of(rt, "lastIndex"))), 0);
    _ = try test_runtime.call_value(rt, P ++ "compile", compiled, &.{reflagged});
    try test_runtime.expect_text(rt, call(rt, P ++ "toString", compiled, &.{}), "/a/i");
    _ = try test_runtime.call_value(rt, P ++ "compile", compiled, &.{});
    try test_runtime.expect_text(rt, call(rt, P ++ "toString", compiled, &.{}), "/(?:)/");
    try test_runtime.expect_thrown(rt, call(rt, P ++ "compile", compiled, &.{ reflagged, t(rt, "g") }), "TypeError");
    try test_runtime.expect_thrown(rt, call(rt, P ++ "compile", compiled, &.{t(rt, "(")}), "SyntaxError");
    try test_runtime.expect_thrown(rt, call(rt, P ++ "compile", n(1), &.{}), "TypeError");
    try test_runtime.expect_thrown(rt, test_runtime.call_getter(rt, P ++ "flags", n(1)), "TypeError");
    // source escapes "/" outside a class and line terminators.
    const terminators = try test_runtime.call_value(rt, "String.fromCharCode", undef, &.{ n(0x2028), n(0x2029) });
    const pattern = try test_runtime.call_value(rt, "String.prototype.concat", t(rt, "a/b\n\r[/]\\/"), &.{terminators});
    const escaped = try test_runtime.call_value(rt, "RegExp", undef, &.{pattern});
    try test_runtime.expect_text(rt, test_runtime.call_getter(rt, P ++ "source", escaped), "a\\/b\\n\\r[/]\\/\\u2028\\u2029");
}

test "RegExp.escape escapes controls, punctuators, white space and lone surrogates" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const t = test_runtime.text;
    const n = test_runtime.number;
    const undef = value_module.undefined_value;
    // Expected from EncodeForRegExpEscape (ES2025 22.2.5.1.1); node 22 has no RegExp.escape.
    try test_runtime.expect_text(rt, test_runtime.call(rt, "RegExp.escape", undef, &.{t(rt, "\t\n\x0b\x0c\r ,-=<>#&!%:;@~'`\"")}), "\\t\\n\\v\\f\\r\\x20\\x2c\\x2d\\x3d\\x3c\\x3e\\x23\\x26\\x21\\x25\\x3a\\x3b\\x40\\x7e\\x27\\x60\\x22");
    try test_runtime.expect_text(rt, test_runtime.call(rt, "RegExp.escape", undef, &.{t(rt, "_\xa0\xe9z")}), "_\\xa0\xe9z");
    // U+2028 and U+3000 are white space above 0xFF; a lone surrogate is escaped too; a pair is kept.
    const wide = try test_runtime.call_value(rt, "String.fromCharCode", undef, &.{ n(0x2028), n(0x3000), n(0xD800), n(0xD83D), n(0xDE00) });
    const pair = try test_runtime.call_value(rt, "String.fromCharCode", undef, &.{ n(0xD83D), n(0xDE00) });
    const expected = try test_runtime.call_value(rt, "String.prototype.concat", t(rt, "\\u2028\\u3000\\ud800"), &.{pair});
    const actual = try test_runtime.call_value(rt, "RegExp.escape", undef, &.{wide});
    try test_runtime.expect_value(test_runtime.call(rt, "Object.is", undef, &.{ actual, expected }), value_module.true_value);
}

test "RegExpExec with a user exec, Symbol.replace substitutions and Symbol.split of empty input" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const t = test_runtime.text;
    const call = test_runtime.call;
    const undef = value_module.undefined_value;
    const P = "RegExp.prototype.";
    const S = "String.prototype.";
    const exec_key = define.key_of(rt, "exec");
    // An exec that returns neither an object nor null is a TypeError; an object counts as a match.
    const custom = try test_runtime.call_value(rt, "RegExp", undef, &.{t(rt, "a")});
    try object.set_property(rt, custom, exec_key, test_runtime.lookup(rt, "Math.abs"));
    try test_runtime.expect_thrown(rt, call(rt, P ++ "test", custom, &.{t(rt, "a")}), "TypeError");
    try object.set_property(rt, custom, exec_key, test_runtime.lookup(rt, "Object"));
    try test_runtime.expect_value(call(rt, P ++ "test", custom, &.{t(rt, "b")}), value_module.true_value);
    // A non-callable exec falls back to the built-in, which needs a RegExp.
    const fallback = try test_runtime.call_value(rt, "RegExp", undef, &.{t(rt, "a")});
    try object.set_property(rt, fallback, exec_key, undef);
    try test_runtime.expect_value(call(rt, P ++ "test", fallback, &.{t(rt, "a")}), value_module.true_value);
    try test_runtime.expect_value(call(rt, P ++ "test", fallback, &.{t(rt, "b")}), value_module.false_value);
    const plain = try test_runtime.call_value(rt, "JSON.parse", undef, &.{t(rt, "{}")});
    try test_runtime.expect_thrown(rt, call(rt, P ++ "test", plain, &.{t(rt, "a")}), "TypeError");
    try test_runtime.expect_thrown(rt, call(rt, P ++ "test", test_runtime.number(1), &.{t(rt, "a")}), "TypeError");
    // match of a global RegExp with no match.
    const global_x = try test_runtime.call_value(rt, "RegExp", undef, &.{ t(rt, "x"), t(rt, "g") });
    try test_runtime.expect_value(call(rt, S ++ "match", t(rt, "abc"), &.{global_x}), value_module.null_value);
    // replace keeps the tail and expands $$, $&, $`, $', two-digit captures and named groups.
    const b = try test_runtime.call_value(rt, "RegExp", undef, &.{t(rt, "b")});
    try test_runtime.expect_text(rt, call(rt, S ++ "replace", t(rt, "abc"), &.{ b, t(rt, "X") }), "aXc");
    try test_runtime.expect_text(rt, call(rt, S ++ "replace", t(rt, "abc"), &.{ b, t(rt, "[$$|$&|$`|$'|$<n>|$9]") }), "a[$|b|a|c|$<n>|$9]c");
    const ten = try test_runtime.call_value(rt, "RegExp", undef, &.{t(rt, "(a)(b)(c)(d)(e)(f)(g)(h)(i)(j)")});
    try test_runtime.expect_text(rt, call(rt, S ++ "replace", t(rt, "abcdefghijk"), &.{ ten, t(rt, "$10|$01|$1|$11") }), "j|a|a|a1k");
    const named = try test_runtime.call_value(rt, "RegExp", undef, &.{t(rt, "(?<n>-)")});
    try test_runtime.expect_text(rt, call(rt, S ++ "replace", t(rt, "a-b"), &.{ named, t(rt, "[$<n>|$<missing>]") }), "a[-|]b");
    // split of empty input: one empty string unless the pattern matches it.
    try test_runtime.expect_text(rt, join(rt, try test_runtime.call_value(rt, S ++ "split", t(rt, ""), &.{try test_runtime.call_value(rt, "RegExp", undef, &.{t(rt, "a")})})), "");
    try test_runtime.expect_number(test_runtime.outcome_of(rt, object.get_property(rt, try test_runtime.call_value(rt, S ++ "split", t(rt, ""), &.{try test_runtime.call_value(rt, "RegExp", undef, &.{t(rt, "a")})}), define.key_of(rt, "length"))), 1);
    try test_runtime.expect_number(test_runtime.outcome_of(rt, object.get_property(rt, try test_runtime.call_value(rt, S ++ "split", t(rt, ""), &.{try test_runtime.call_value(rt, "RegExp", undef, &.{t(rt, "(?:)")})}), define.key_of(rt, "length"))), 0);
    const x_i = try test_runtime.call_value(rt, "RegExp", undef, &.{ t(rt, "x"), t(rt, "i") });
    try test_runtime.expect_text(rt, join(rt, try test_runtime.call_value(rt, S ++ "split", t(rt, "aXbX"), &.{x_i})), "a|b|");
}

//
// A replacer for the test below: collects garbage, then returns the matched text it was given,
// so a match the replace had collected but not rooted would be freed before it is read.
//
fn collect_then_return_match(rt: *runtime_state.Runtime, call: *const define.NativeCall) runtime_state.Thrown!value_module.Value {
    gc.collect_garbage(rt);
    return define.argument(call, 0);
}

test "[Symbol.replace] keeps every match it collected alive while a replacer collects garbage" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const t = test_runtime.text;
    const undef = value_module.undefined_value;
    const digits = try test_runtime.call_value(rt, "RegExp", undef, &.{ t(rt, "(\\d)"), t(rt, "g") });
    const replacer = define.create_function(rt, collect_then_return_match, t(rt, "replacer"), 1);
    var input: [400]u8 = undefined;
    for (&input, 0..) |*byte, index| {
        byte.* = if (index % 2 == 0) 'a' else '0' + @as(u8, @intCast(index % 10));
    }
    try test_runtime.expect_text(rt, test_runtime.call(rt, "String.prototype.replace", t(rt, &input), &.{ digits, replacer }), &input);
    try std.testing.expectEqual(@as(usize, 0), rt.rooted_values.items.len);
}

test "pair_start moves an index inside a surrogate pair to the pair's start" {
    const units = [_]u16{ 0xD83D, 0xDE00, 'a', 0xDE01 };
    try std.testing.expectEqual(@as(usize, 0), regexp.pair_start(&units, 1));
    try std.testing.expectEqual(@as(usize, 0), regexp.pair_start(&units, 0));
    try std.testing.expectEqual(@as(usize, 2), regexp.pair_start(&units, 2));
    // A lone low surrogate after a letter is no pair.
    try std.testing.expectEqual(@as(usize, 3), regexp.pair_start(&units, 3));
    try std.testing.expectEqual(@as(usize, 4), regexp.pair_start(&units, 4));
}

test "index_pair gives [start, end] for a capture that took part and undefined otherwise" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const captures = [_]i64{ 2, 7, -1, -1, 3, 5 };
    const whole = regexp.index_pair(rt, &captures, 0);
    try std.testing.expect(value_module.is_object(whole));
    try std.testing.expectEqual(@as(u64, 2), array_module.length_of(whole));
    const elements = array_module.dense_elements_of(whole);
    try std.testing.expectEqual(@as(f64, 2), value_module.to_number_unchecked(elements[0]));
    try std.testing.expectEqual(@as(f64, 7), value_module.to_number_unchecked(elements[1]));
    try std.testing.expectEqual(value_module.undefined_value, regexp.index_pair(rt, &captures, 1));
    const last = array_module.dense_elements_of(regexp.index_pair(rt, &captures, 2));
    try std.testing.expectEqual(@as(f64, 5), value_module.to_number_unchecked(last[1]));
}
