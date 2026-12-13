//
// Tests string.zig.
//

const std = @import("std");
const intern = @import("intern.zig");
const platform_module = @import("platform.zig");
const realm = @import("realm.zig");
const runtime_state = @import("runtime-state.zig");
const string = @import("string.zig");
const value_module = @import("value.zig");

const testing = std.testing;

const Runtime = runtime_state.Runtime;
const Value = value_module.Value;

const imports_none: [1]u64 = .{0};

//
// Makes a runtime on the host for one test.
//
pub fn create_test_runtime(platform: *platform_module.Platform) *Runtime {
    platform_module.init_platform(platform, .linux, &imports_none);
    return realm.create_runtime(platform, @frameAddress());
}

//
// Returns a string value's units as WTF-8, owned by the testing allocator.
//
fn wtf8_of(rt: *Runtime, value: Value, replace: bool) ![]u8 {
    var output: std.ArrayList(u8) = .empty;
    errdefer output.deinit(testing.allocator);
    try string.append_utf8(rt, &output, testing.allocator, value, replace);
    return output.toOwnedSlice(testing.allocator);
}

test "allocate_string makes narrow and wide cells" {
    var platform: platform_module.Platform = undefined;
    const rt = create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const narrow = string.allocate_string(rt, 3, false);
    try testing.expectEqual(@as(u32, 3), narrow.length);
    try testing.expectEqual(@as(usize, 3), string.latin1_units_of(narrow).len);
    const wide = string.allocate_string(rt, 2, true);
    try testing.expect(wide.header.kind_bits & string.kind_bit_wide != 0);
    try testing.expectEqual(@as(usize, 2), string.utf16_units_of(wide).len);
    const empty = string.allocate_string(rt, 0, false);
    try testing.expectEqual(@as(u32, 0), string.length_of(string.value_of_string(empty)));
}

test "string_from_latin1 and string_from_utf16 store the units" {
    var platform: platform_module.Platform = undefined;
    const rt = create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const latin1 = string.string_from_latin1(rt, "ab\xe9");
    try testing.expect(string.equals_latin1(rt, latin1, "ab\xe9"));
    const narrowed = string.string_from_utf16(rt, &.{ 'x', 0xFF });
    try testing.expect(string.flat_of(rt, narrowed).header.kind_bits & string.kind_bit_wide == 0);
    try testing.expect(string.equals_latin1(rt, narrowed, "x\xff"));
    const wide = string.string_from_utf16(rt, &.{ 'x', 0x100 });
    try testing.expect(string.flat_of(rt, wide).header.kind_bits & string.kind_bit_wide != 0);
    try testing.expectEqual(@as(u32, 2), string.length_of(wide));
}

test "string_from_wtf8 decodes every sequence length" {
    var platform: platform_module.Platform = undefined;
    const rt = create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const ascii = string.string_from_wtf8(rt, "plain");
    try testing.expect(string.equals_latin1(rt, ascii, "plain"));
    const latin1 = string.string_from_wtf8(rt, "caf\xc3\xa9");
    try testing.expect(string.equals_latin1(rt, latin1, "caf\xe9"));
    const bmp = string.string_from_wtf8(rt, "\xe2\x82\xac");
    const bmp_units = string.units_of(rt, bmp);
    try testing.expectEqual(@as(u16, 0x20AC), string.unit_at(bmp_units, 0));
    const astral = string.string_from_wtf8(rt, "\xf0\x9f\x98\x80");
    const astral_units = string.units_of(rt, astral);
    try testing.expectEqual(@as(usize, 2), string.units_length(astral_units));
    try testing.expectEqual(@as(u16, 0xD83D), string.unit_at(astral_units, 0));
    try testing.expectEqual(@as(u16, 0xDE00), string.unit_at(astral_units, 1));
    const lone = string.string_from_wtf8(rt, "\xed\xa0\x80");
    try testing.expectEqual(@as(u16, 0xD800), string.unit_at(string.units_of(rt, lone), 0));
    const invalid = string.string_from_wtf8(rt, "\xff");
    try testing.expectEqual(@as(u16, 0xFFFD), string.unit_at(string.units_of(rt, invalid), 0));
}

test "decode_wtf8 rejects malformed sequences" {
    try testing.expectEqual(@as(u21, 'a'), string.decode_wtf8("a").code_point);
    const two = string.decode_wtf8("\xc3\xa9");
    try testing.expectEqual(@as(u21, 0xE9), two.code_point);
    try testing.expectEqual(@as(u32, 2), two.byte_count);
    try testing.expectEqual(@as(u32, 3), string.decode_wtf8("\xe2\x82\xac").byte_count);
    try testing.expectEqual(@as(u32, 4), string.decode_wtf8("\xf0\x9f\x98\x80").byte_count);
    const replacement: string.DecodedCodePoint = .{ .code_point = 0xFFFD, .byte_count = 1 };
    // A continuation byte alone, a sequence cut short, a bad continuation, an overlong form and
    // a code point above U+10FFFF each decode to one U+FFFD.
    try testing.expectEqual(replacement, string.decode_wtf8("\x80"));
    try testing.expectEqual(replacement, string.decode_wtf8("\xe2\x82"));
    try testing.expectEqual(replacement, string.decode_wtf8("\xc3A"));
    try testing.expectEqual(replacement, string.decode_wtf8("\xc0\x80"));
    try testing.expectEqual(replacement, string.decode_wtf8("\xf4\x90\x80\x80"));
}

test "concat joins short strings flat and long strings as ropes" {
    var platform: platform_module.Platform = undefined;
    const rt = create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const empty = string.string_from_latin1(rt, "");
    const a = string.string_from_latin1(rt, "ab");
    try testing.expectEqual(a, try string.concat(rt, empty, a));
    try testing.expectEqual(a, try string.concat(rt, a, empty));
    const wide = string.string_from_utf16(rt, &.{0x3B1});
    const short = try string.concat(rt, a, wide);
    const short_cell: *const string.StringCell = @ptrFromInt(value_module.pointer_of(short));
    try testing.expectEqual(heap_kind_string(), short_cell.header.kind);
    const short_units = string.units_of(rt, short);
    try testing.expectEqual(@as(u16, 'a'), string.unit_at(short_units, 0));
    try testing.expectEqual(@as(u16, 0x3B1), string.unit_at(short_units, 2));

    const long_left = string.string_from_latin1(rt, "abcdefghijklmnopqrstuvwxyz");
    const long_right = string.string_from_utf16(rt, &.{ 0x3B1, 0x3B2 });
    const rope = try string.concat(rt, long_left, long_right);
    const rope_cell: *string.RopeCell = @ptrFromInt(value_module.pointer_of(rope));
    try testing.expectEqual(heap_kind_rope(), rope_cell.header.kind);
    try testing.expectEqual(@as(u32, 28), string.length_of(rope));
    try testing.expect(string.is_wide_tree(rt, rope));
    const nested = try string.concat(rt, rope, try string.concat(rt, long_left, a));
    try testing.expectEqual(@as(u32, 56), string.length_of(nested));
    const flat = string.flat_of(rt, nested);
    try testing.expectEqual(@as(u32, 56), flat.length);
    // A flattened rope keeps its flat string and gives it back the second time.
    try testing.expectEqual(flat, string.flat_of(rt, nested));
    const units = string.units_of(rt, nested);
    try testing.expectEqual(@as(u16, 0x3B2), string.unit_at(units, 27));
    try testing.expectEqual(@as(u16, 'b'), string.unit_at(units, 55));
    // A rope whose left half is a flattened rope is walked through to the flat string.
    const outer = try string.concat(rt, nested, long_left);
    try testing.expect(string.equals(rt, string.substring(rt, outer, 0, 56), nested));
    try testing.expectEqual(@as(u32, 82), string.flat_of(rt, outer).length);
}

test "concat throws a RangeError past length_max" {
    var platform: platform_module.Platform = undefined;
    const rt = create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const long_left = string.string_from_latin1(rt, "abcdefghijklmnopqrstuvwxyz");
    const rope = try string.concat(rt, long_left, long_left);
    const rope_cell: *string.RopeCell = @ptrFromInt(value_module.pointer_of(rope));
    // Only the length is read before the throw, so a rope that claims length_max stands in for
    // a real string of that length.
    rope_cell.length = string.length_max;
    try testing.expectError(error.Thrown, string.concat(rt, rope, long_left));
}

test "is_wide_tree finds a wide piece on either side" {
    var platform: platform_module.Platform = undefined;
    const rt = create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const narrow = string.string_from_latin1(rt, "abcdefghijklmnopqrstuvwxyz");
    try testing.expect(!string.is_wide_tree(rt, narrow));
    const narrow_rope = try string.concat(rt, narrow, narrow);
    try testing.expect(!string.is_wide_tree(rt, narrow_rope));
    _ = string.flat_of(rt, narrow_rope);
    try testing.expect(!string.is_wide_tree(rt, narrow_rope));
    const wide = string.string_from_utf16(rt, &.{0x100});
    try testing.expect(string.is_wide_tree(rt, try string.concat(rt, wide, narrow)));
}

test "copy_units widens Latin-1 into a wide target" {
    var platform: platform_module.Platform = undefined;
    const rt = create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const target = string.allocate_string(rt, 3, true);
    string.copy_units(target, 0, string.flat_of(rt, string.string_from_latin1(rt, "ab")));
    string.copy_units(target, 2, string.flat_of(rt, string.string_from_utf16(rt, &.{0x100})));
    try testing.expectEqualSlices(u16, &.{ 'a', 'b', 0x100 }, string.utf16_units_of(target));
    const narrow = string.allocate_string(rt, 2, false);
    string.copy_units(narrow, 0, string.flat_of(rt, string.string_from_latin1(rt, "xy")));
    try testing.expectEqualStrings("xy", string.latin1_units_of(narrow));
}

test "substring returns the same value for the whole range" {
    var platform: platform_module.Platform = undefined;
    const rt = create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const value = string.string_from_latin1(rt, "hello");
    try testing.expectEqual(value, string.substring(rt, value, 0, 5));
    try testing.expect(string.equals_latin1(rt, string.substring(rt, value, 1, 3), "el"));
    const wide = string.string_from_utf16(rt, &.{ 0x100, 'a', 0x101 });
    const middle = string.substring(rt, wide, 1, 3);
    try testing.expectEqual(@as(u32, 2), string.length_of(middle));
    try testing.expectEqual(@as(u16, 0x101), string.unit_at(string.units_of(rt, middle), 1));
}

test "equals and compare order units" {
    var platform: platform_module.Platform = undefined;
    const rt = create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const a = string.string_from_latin1(rt, "abc");
    try testing.expect(string.equals(rt, a, a));
    try testing.expect(string.equals(rt, a, string.string_from_latin1(rt, "abc")));
    try testing.expect(!string.equals(rt, a, string.string_from_latin1(rt, "ab")));
    try testing.expect(!string.equals(rt, a, string.string_from_latin1(rt, "abd")));
    const first = intern.intern_latin1(rt, "interned-one");
    const second = intern.intern_latin1(rt, "interned-two");
    try testing.expect(!string.equals(rt, first, second));
    try testing.expect(string.equals(rt, first, string.string_from_latin1(rt, "interned-one")));
    const wide = string.string_from_utf16(rt, &.{ 'a', 'b', 0x100 });
    try testing.expectEqual(std.math.Order.lt, string.compare(rt, a, wide));
    try testing.expectEqual(std.math.Order.gt, string.compare(rt, wide, a));
    try testing.expectEqual(std.math.Order.eq, string.compare(rt, wide, wide));
    const prefix = string.string_from_utf16(rt, &.{ 'a', 0x100 });
    const longer = string.string_from_utf16(rt, &.{ 'a', 0x100, 'z' });
    try testing.expectEqual(std.math.Order.lt, string.compare(rt, prefix, longer));
    try testing.expectEqual(std.math.Order.lt, string.compare(rt, a, string.string_from_latin1(rt, "abd")));
}

test "hash_of matches hash_of_latin1 and is kept" {
    var platform: platform_module.Platform = undefined;
    const rt = create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const value = string.string_from_latin1(rt, "key");
    const hash = string.hash_of(rt, value);
    try testing.expect(hash != 0);
    try testing.expectEqual(string.hash_of_latin1("key"), hash);
    try testing.expectEqual(hash, string.hash_of(rt, value));
    const wide = string.string_from_utf16(rt, &.{ 'k', 0x100 });
    try testing.expect(string.hash_of(rt, wide) != string.hash_of_latin1("k\x00"));
    try testing.expectEqual(string.hash_of_latin1(""), string.hash_of(rt, string.string_from_latin1(rt, "")));
}

test "equals_latin1 compares narrow and wide units" {
    var platform: platform_module.Platform = undefined;
    const rt = create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const narrow = string.string_from_latin1(rt, "ab");
    try testing.expect(!string.equals_latin1(rt, narrow, "abc"));
    try testing.expect(!string.equals_latin1(rt, narrow, "ac"));
    const wide = string.string_from_utf16(rt, &.{ 'a', 0x100 });
    try testing.expect(!string.equals_latin1(rt, wide, "ab"));
    // A wide string whose units all fit a byte can still be built by flattening a wide rope.
    const target = string.allocate_string(rt, 2, true);
    string.utf16_units_of(target)[0] = 'a';
    string.utf16_units_of(target)[1] = 'b';
    try testing.expect(string.equals_latin1(rt, string.value_of_string(target), "ab"));
}

test "append_utf8 writes WTF-8 and replaces lone surrogates on request" {
    var platform: platform_module.Platform = undefined;
    const rt = create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const narrow = try wtf8_of(rt, string.string_from_latin1(rt, "a\xe9"), false);
    defer testing.allocator.free(narrow);
    try testing.expectEqualStrings("a\xc3\xa9", narrow);
    const units = [_]u16{ 0x20AC, 0xD83D, 0xDE00, 0xD800, 'x', 0xDC00, 0xD800 };
    const value = string.string_from_utf16(rt, &units);
    const kept = try wtf8_of(rt, value, false);
    defer testing.allocator.free(kept);
    try testing.expectEqualStrings(
        "\xe2\x82\xac\xf0\x9f\x98\x80\xed\xa0\x80x\xed\xb0\x80\xed\xa0\x80",
        kept,
    );
    const replaced = try wtf8_of(rt, value, true);
    defer testing.allocator.free(replaced);
    try testing.expectEqualStrings(
        "\xe2\x82\xac\xf0\x9f\x98\x80\xef\xbf\xbdx\xef\xbf\xbd\xef\xbf\xbd",
        replaced,
    );
}

test "append_code_point writes one to four bytes" {
    var output: std.ArrayList(u8) = .empty;
    defer output.deinit(testing.allocator);
    try string.append_code_point(&output, testing.allocator, 'A');
    try string.append_code_point(&output, testing.allocator, 0x7FF);
    try string.append_code_point(&output, testing.allocator, 0xFFFF);
    try string.append_code_point(&output, testing.allocator, 0x10FFFF);
    try testing.expectEqualStrings("A\xdf\xbf\xef\xbf\xbf\xf4\x8f\xbf\xbf", output.items);
}

test "array_index_of accepts only canonical indexes" {
    var platform: platform_module.Platform = undefined;
    const rt = create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    try testing.expectEqual(@as(?u32, 42), string.array_index_of(rt, string.string_from_latin1(rt, "42")));
    try testing.expectEqual(@as(?u32, null), string.array_index_of(rt, string.string_from_latin1(rt, "")));
    try testing.expectEqual(@as(?u32, null), string.array_index_of(rt, string.string_from_latin1(rt, "12345678901")));
    try testing.expectEqual(@as(?u32, null), string.array_index_of(rt, string.string_from_utf16(rt, &.{ '1', 0x100 })));
    try testing.expectEqual(@as(?u32, 0), string.array_index_of_bytes("0"));
    try testing.expectEqual(@as(?u32, null), string.array_index_of_bytes(""));
    try testing.expectEqual(@as(?u32, null), string.array_index_of_bytes("01"));
    try testing.expectEqual(@as(?u32, null), string.array_index_of_bytes("12345678901"));
    try testing.expectEqual(@as(?u32, null), string.array_index_of_bytes("1a"));
    try testing.expectEqual(@as(?u32, 4294967294), string.array_index_of_bytes("4294967294"));
    try testing.expectEqual(@as(?u32, null), string.array_index_of_bytes("4294967295"));
}

fn heap_kind_string() @TypeOf(@as(string.StringCell, undefined).header.kind) {
    return .string;
}

fn heap_kind_rope() @TypeOf(@as(string.StringCell, undefined).header.kind) {
    return .rope;
}
