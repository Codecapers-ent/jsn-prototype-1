//
// Tests intern.zig.
//

const std = @import("std");
const heap = @import("heap.zig");
const intern = @import("intern.zig");
const platform_module = @import("platform.zig");
const realm = @import("realm.zig");
const runtime_state = @import("runtime-state.zig");
const string = @import("string.zig");
const value_module = @import("value.zig");

const testing = std.testing;

const Runtime = runtime_state.Runtime;

const imports_none: [1]u64 = .{0};

//
// Makes a runtime on the host for one test.
//
pub fn create_test_runtime(platform: *platform_module.Platform) *Runtime {
    platform_module.init_platform(platform, .linux, &imports_none);
    return realm.create_runtime(platform, @frameAddress());
}

test "intern_latin1 returns the same string for equal text" {
    var platform: platform_module.Platform = undefined;
    const rt = create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const first = intern.intern_latin1(rt, "intern-test-word");
    const second = intern.intern_latin1(rt, "intern-test-word");
    try testing.expectEqual(first, second);
    try testing.expect(intern.is_interned(first));
    try testing.expect(intern.intern_latin1(rt, "intern-test-other") != first);
}

test "intern_string finds an interned string and interns a new one in place" {
    var platform: platform_module.Platform = undefined;
    const rt = create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const interned = intern.intern_latin1(rt, "shared-text");
    const copy = string.string_from_latin1(rt, "shared-text");
    try testing.expect(!intern.is_interned(copy));
    try testing.expectEqual(interned, intern.intern_string(rt, copy));
    try testing.expectEqual(interned, intern.intern_string(rt, interned));
    const fresh = string.string_from_latin1(rt, "fresh-text");
    try testing.expectEqual(fresh, intern.intern_string(rt, fresh));
    try testing.expect(intern.is_interned(fresh));
    try testing.expectEqual(fresh, intern.intern_latin1(rt, "fresh-text"));
}

test "intern_string flattens a rope and is_interned is false for a rope" {
    var platform: platform_module.Platform = undefined;
    const rt = create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const left = string.string_from_latin1(rt, "a-fairly-long-left-half-");
    const right = string.string_from_latin1(rt, "and-a-fairly-long-right-half");
    const joined = try string.concat(rt, left, right);
    const header: *const heap.CellHeader = @ptrFromInt(value_module.pointer_of(joined));
    if (header.kind != .string) {
        try testing.expect(!intern.is_interned(joined));
    }
    const interned = intern.intern_string(rt, joined);
    try testing.expect(intern.is_interned(interned));
    try testing.expectEqual(interned, intern.intern_latin1(rt, "a-fairly-long-left-half-and-a-fairly-long-right-half"));
}

test "intern_wtf8 interns ASCII and non-ASCII text" {
    var platform: platform_module.Platform = undefined;
    const rt = create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    try testing.expectEqual(intern.intern_latin1(rt, "plain"), intern.intern_wtf8(rt, "plain"));
    const accented = intern.intern_wtf8(rt, "caf\xC3\xA9");
    try testing.expectEqual(accented, intern.intern_wtf8(rt, "caf\xC3\xA9"));
    try testing.expectEqual(@as(u32, 4), string.length_of(accented));
    const snowman = intern.intern_wtf8(rt, "\xE2\x98\x83");
    try testing.expectEqual(snowman, intern.intern_wtf8(rt, "\xE2\x98\x83"));
}

test "the table grows and keeps every string findable" {
    var platform: platform_module.Platform = undefined;
    const rt = create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const before = rt.intern_table.len;
    var buffer: [32]u8 = undefined;
    var first: value_module.Value = 0;
    for (0..before) |position| {
        const text = try std.fmt.bufPrint(&buffer, "grow-{d}", .{position});
        const made = intern.intern_latin1(rt, text);
        if (position == 0) {
            first = made;
        }
    }
    try testing.expect(rt.intern_table.len > before);
    try testing.expectEqual(first, intern.intern_latin1(rt, "grow-0"));
}

test "remove_unmarked_strings removes only unmarked entries and inserts reuse them" {
    var platform: platform_module.Platform = undefined;
    const rt = create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const doomed = intern.intern_latin1(rt, "doomed-string");
    const doomed_header: *heap.CellHeader = @ptrFromInt(value_module.pointer_of(doomed));
    for (rt.intern_table) |entry| {
        if (entry > intern.removed_entry) {
            const header: *heap.CellHeader = @ptrFromInt(entry);
            header.marked = true;
        }
    }
    doomed_header.marked = false;
    const count = rt.intern_count;
    intern.remove_unmarked_strings(rt);
    try testing.expectEqual(count - 1, rt.intern_count);
    try testing.expectEqual(@as(u64, 1), rt.intern_removed_count);
    for (rt.intern_table) |entry| {
        if (entry > intern.removed_entry) {
            const header: *heap.CellHeader = @ptrFromInt(entry);
            header.marked = false;
        }
    }
    const again = intern.intern_latin1(rt, "doomed-string");
    try testing.expect(again != doomed);
    try testing.expectEqual(count, rt.intern_count);
}

test "__insert_grow keeps the capacity when removed entries fill it" {
    var platform: platform_module.Platform = undefined;
    const rt = create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const length = rt.intern_table.len;
    rt.intern_removed_count += rt.intern_count;
    const live = rt.intern_count;
    rt.intern_count = 0;
    intern.__insert_grow(rt);
    try testing.expectEqual(length, rt.intern_table.len);
    try testing.expectEqual(live, rt.intern_count);
    try testing.expectEqual(@as(u64, 0), rt.intern_removed_count);
}

test "__find returns null on an empty table and deinit_intern_table empties it" {
    var platform: platform_module.Platform = undefined;
    const rt = create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const saved = rt.intern_table;
    const saved_count = rt.intern_count;
    rt.intern_table = &.{};
    try testing.expectEqual(@as(?value_module.Value, null), intern.__find(rt, 7, 0, "x"));
    rt.intern_table = saved;
    _ = saved_count;
    intern.deinit_intern_table(rt);
    try testing.expectEqual(@as(usize, 0), rt.intern_table.len);
    try testing.expectEqual(@as(u64, 0), rt.intern_count);
    intern.deinit_intern_table(rt);
}
