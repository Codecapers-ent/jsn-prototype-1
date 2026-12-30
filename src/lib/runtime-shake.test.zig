//
// Tests of runtime-shake: which nodes of the test package a root keeps, where they go and the
// patches their relocations make.
//

const std = @import("std");
const pack_runtime_test = @import("../pack-runtime.test.zig");
const pack_runtime = @import("../pack-runtime.zig");
const runtime_image = @import("runtime-image.zig");
const runtime_pack = @import("runtime-pack.zig");
const runtime_shake = @import("runtime-shake.zig");

const testing = std.testing;

test "the run alignment is a power of two" {
    try testing.expect(std.math.isPowerOfTwo(runtime_shake.run_alignment));
}

test "shaking keeps only what jsn_runtime_start reaches and lays it out by segment" {
    const gpa = testing.allocator;
    var pack: runtime_pack.RuntimePack = undefined;
    const bytes = try pack_runtime_test.pack_x86_64_object(gpa, &pack);
    defer gpa.free(bytes);
    const start = pack.symbols[runtime_pack.find_symbol(&pack, "jsn_runtime_start").?].node;

    var image: runtime_image.RuntimeImage = undefined;
    const parents = try gpa.alloc(u32, pack.node_size.len);
    defer gpa.free(parents);
    try runtime_shake.shake_runtime(gpa, &pack, &.{start}, &image, parents);
    defer runtime_shake.free_shaken_image(gpa, &image);

    // The second string, jsn_runtime_start, helper and the global offset table slot of `weak`.
    try testing.expectEqualSlices(u32, &.{ 1, 2, 3, 6 }, image.live_nodes);
    try testing.expectEqual(runtime_image.not_kept, image.node_addresses[0]);
    try testing.expectEqual(runtime_image.not_kept, image.node_addresses[4]);
    try testing.expectEqual(runtime_image.not_kept, image.node_addresses[7]);
    try testing.expectEqual(runtime_image.not_kept, parents[start]);
    try testing.expectEqual(start, parents[3]);

    // Read-only data and code in one segment, then writable data on its own page.
    try testing.expectEqual(@as(usize, 2), image.segments.len);
    try testing.expect(image.segments[0].is_executable and !image.segments[0].is_writable);
    try testing.expect(image.segments[1].is_writable);
    try testing.expectEqual(@as(u64, 0x1000), image.segments[1].address);
    try testing.expectEqual(@as(u64, 0x2000), image.end_address);
    // The string keeps its offset from a multiple of the run alignment, and helper follows
    // jsn_runtime_start as in the package, in one run.
    // jsn_runtime_start's bytes are 16 bytes into the package's content, so its run starts 16
    // bytes into the segment, after the string.
    try testing.expectEqual(@as(u32, 4), image.node_addresses[1]);
    try testing.expectEqual(@as(u32, 0x10), image.node_addresses[2]);
    try testing.expectEqual(@as(u32, 0x20), image.node_addresses[3]);
    try testing.expectEqual(@as(usize, 3), image.runs.len);
    try testing.expectEqual(@as(u32, 2), image.runs[1].node_count);
    try testing.expectEqual(@as(u32, 32), image.runs[1].size);
    try testing.expectEqual(@as(u64, 4), image.relocation_total);
    // Only exported symbols that are kept have an address.
    try testing.expectEqual(@as(?u64, 0x10), image.symbols.get("jsn_runtime_start"));
    try testing.expectEqual(@as(?u64, null), image.symbols.get("jsn_unused"));
    try testing.expectEqual(@as(u32, 1), image.symbols.count());
    try testing.expectEqual(@as(u64, 0x10), runtime_shake.symbol_address(&image, runtime_pack.find_symbol(&pack, "jsn_runtime_start").?));
    try testing.expectEqual(@as(usize, 0), image.relocations.len);

    // The code run's patches, for a runtime at 0x400000.
    var patches: [4]runtime_shake.Patch = undefined;
    const count = try runtime_shake.run_patches(&image, image.runs[1], 0x400000, &patches);
    try testing.expectEqual(@as(usize, 4), count);
    // The call of helper: helper's address minus the end of the field.
    try testing.expectEqual(@as(u32, 1), patches[0].offset);
    try testing.expectEqual(@as(u64, @as(u32, @bitCast(@as(i32, 0x20 - 0x11 - 4)))), patches[0].value);
    // The second string's address minus the end of the field.
    try testing.expectEqual(@as(u64, @as(u32, @bitCast(@as(i32, 4 - 0x15 - 4)))), patches[1].value);
    // The slot that holds weak's address.
    try testing.expectEqual(@as(u64, @as(u32, @bitCast(@as(i32, @as(i32, @intCast(image.node_addresses[6])) - 0x19 - 4)))), patches[2].value);
    // The call of the undefined weak symbol goes to the next instruction.
    try testing.expectEqual(@as(u64, 0), patches[3].value);
}

test "a table of addresses lists its slots for the loader" {
    const gpa = testing.allocator;
    var pack: runtime_pack.RuntimePack = undefined;
    const bytes = try pack_runtime_test.pack_x86_64_object(gpa, &pack);
    defer gpa.free(bytes);
    const table = pack.symbols[runtime_pack.find_symbol(&pack, "jsn_table").?].node;
    const counter = pack.symbols[runtime_pack.find_symbol(&pack, "jsn_counter").?].node;

    var image: runtime_image.RuntimeImage = undefined;
    try runtime_shake.shake_runtime(gpa, &pack, &.{ table, counter, table }, &image, null);
    defer runtime_shake.free_shaken_image(gpa, &image);
    // helper, the table and the bss counter.
    try testing.expectEqualSlices(u32, &.{ 3, 5, 7 }, image.live_nodes);
    try testing.expectEqual(@as(usize, 1), image.relocations.len);
    try testing.expectEqual(@as(u64, image.node_addresses[5]), image.relocations[0].address);
    try testing.expectEqual(@as(u64, image.node_addresses[3]), image.relocations[0].addend);
    // The bss counter takes memory but no bytes in the file.
    const data = image.segments[image.segments.len - 1];
    try testing.expect(data.memory_size > data.file_size);
    var patches: [1]runtime_shake.Patch = undefined;
    const run = image.runs[image.runs.len - 1];
    try testing.expectEqual(@as(usize, 1), try runtime_shake.run_patches(&image, run, 0x10000, &patches));
    try testing.expectEqual(@as(u8, 8), patches[0].size);
    try testing.expectEqual(@as(u64, 0x10000 + image.node_addresses[3]), patches[0].value);
}

test "aarch64 relocations patch the fields of their instructions" {
    const gpa = testing.allocator;
    // adrp x0, 0; add x0, x0, 0; ldr x0, [x0]; bl 0; b 0; a 32-bit word; ldrb w0, [x0]
    const code = [_]u32{ 0x90000000, 0x91000000, 0xf9400000, 0x94000000, 0x14000000, 0, 0x39400000 };
    const object = try pack_runtime_test.build_object(gpa, .aarch64, &.{
        .{ .name = ".text.jsn_runtime_start", .flags = pack_runtime_test.code_flags, .bytes = std.mem.sliceAsBytes(&code), .alignment = 4 },
        .{ .name = ".rodata.value", .flags = pack_runtime_test.rodata_flags, .bytes = "0123456789abcdef", .alignment = 16 },
        .{ .name = ".text.far", .flags = pack_runtime_test.code_flags, .bytes = &([_]u8{0} ** 4), .alignment = 4 },
    }, &.{
        .{ .name = "jsn_runtime_start", .section = 1 },
        .{ .name = "value", .section = 2, .binding = 0, .kind = 1 },
        .{ .name = "far", .section = 3, .binding = 0 },
        .{ .name = "weak", .section = 0, .binding = pack_runtime.STB_WEAK },
    }, &.{
        .{ .section = 1, .offset = 0, .type = pack_runtime.R_AARCH64_ADR_PREL_PG_HI21, .symbol = 2, .addend = 8 },
        .{ .section = 1, .offset = 4, .type = pack_runtime.R_AARCH64_ADD_ABS_LO12_NC, .symbol = 2, .addend = 8 },
        .{ .section = 1, .offset = 8, .type = pack_runtime.R_AARCH64_LDST64_ABS_LO12_NC, .symbol = 2, .addend = 8 },
        .{ .section = 1, .offset = 12, .type = pack_runtime.R_AARCH64_CALL26, .symbol = 3 },
        .{ .section = 1, .offset = 16, .type = pack_runtime.R_AARCH64_JUMP26, .symbol = 4 },
        .{ .section = 1, .offset = 20, .type = pack_runtime.R_AARCH64_PREL32, .symbol = 2 },
        .{ .section = 1, .offset = 24, .type = pack_runtime.R_AARCH64_LDST8_ABS_LO12_NC, .symbol = 2, .addend = 3 },
    });
    defer gpa.free(object);
    var problem: pack_runtime.Problem = .{};
    const bytes = try pack_runtime.pack_object(gpa, object, &problem);
    defer gpa.free(bytes);
    var pack: runtime_pack.RuntimePack = undefined;
    try runtime_pack.read_runtime_pack(bytes, &pack);
    const start = pack.symbols[runtime_pack.find_symbol(&pack, "jsn_runtime_start").?].node;

    var image: runtime_image.RuntimeImage = undefined;
    try runtime_shake.shake_runtime(gpa, &pack, &.{start}, &image, null);
    defer runtime_shake.free_shaken_image(gpa, &image);
    const value = image.node_addresses[0] + 8;
    const code_address = image.node_addresses[start];
    const far = image.node_addresses[start + 1];
    try testing.expectEqual(@as(u32, 0), image.node_addresses[0]);
    // The code follows the read-only data in the same segment, at its offset from a multiple of
    // the run alignment.
    try testing.expectEqual(@as(u64, pack.node_content[start] % runtime_shake.run_alignment), code_address % runtime_shake.run_alignment);
    try testing.expect(code_address > value);

    const base: u64 = 0x100000000;
    var patches: [7]runtime_shake.Patch = undefined;
    const run = image.runs[1];
    try testing.expectEqual(@as(usize, 7), try runtime_shake.run_patches(&image, run, base, &patches));
    // adrp: the value's page less the code's page.
    const pages: u32 = @bitCast(@as(i32, @intCast((@as(i64, value) >> 12) - (@as(i64, code_address) >> 12))));
    try testing.expectEqual(@as(u64, 0x90000000 | (pages & 3) << 29 | ((pages >> 2) & 0x7ffff) << 5), patches[0].value);
    try testing.expectEqual(@as(u64, 0x91000000 | @as(u32, value & 0xfff) << 10), patches[1].value);
    try testing.expectEqual(@as(u64, 0xf9400000 | @as(u32, (value & 0xfff) >> 3) << 10), patches[2].value);
    try testing.expectEqual(@as(u64, 0x94000000 | (far - (code_address + 12)) >> 2), patches[3].value);
    // A branch to an undefined weak symbol goes to the next instruction.
    try testing.expectEqual(@as(u64, 0x14000001), patches[4].value);
    const delta: i64 = @as(i64, image.node_addresses[0]) - @as(i64, code_address + 20);
    try testing.expectEqual(@as(u64, @as(u32, @bitCast(@as(i32, @intCast(delta))))), patches[5].value);
    try testing.expectEqual(@as(u64, 0x39400000 | @as(u32, (image.node_addresses[0] + 3) & 0xfff) << 10), patches[6].value);
}

test "a relocation out of an instruction's reach is an error" {
    const gpa = testing.allocator;
    var pack: runtime_pack.RuntimePack = undefined;
    const bytes = try pack_runtime_test.pack_x86_64_object(gpa, &pack);
    defer gpa.free(bytes);
    const start = pack.symbols[runtime_pack.find_symbol(&pack, "jsn_runtime_start").?].node;
    var image: runtime_image.RuntimeImage = undefined;
    try runtime_shake.shake_runtime(gpa, &pack, &.{start}, &image, null);
    defer runtime_shake.free_shaken_image(gpa, &image);
    // Moving helper 4 GiB away puts it beyond a 32-bit displacement.
    image.node_addresses[3] = std.math.maxInt(u32) - 16;
    const relocation = runtime_pack.node_relocations_of(&pack, start)[0];
    try testing.expectError(error.RelocationOutOfRange, runtime_shake.relocation_patch(&image, start, relocation, 0x400000));
}

//
// Packs an object whose jsn_runtime_start refers to the slots of four members, push, length,
// @@iterator and unused, of which push is Array.prototype's and unused Object.prototype's
// (define.Holder), to the marker of Symbol.iterator and to the primordial's name
// ArrayPrototypeGetLength, with a marker of the global Array, and shakes it with `names` as the
// program's names, returning whether each member's code was kept.
//
fn shake_members(names: runtime_shake.ProgramNames) ![4]bool {
    const gpa = testing.allocator;
    const code = [_]u8{0x90} ** 16;
    const slot = [_]u8{0} ** 8;
    const code_flags = pack_runtime_test.code_flags;
    const slot_flags = pack_runtime.SHF_ALLOC | pack_runtime.SHF_WRITE;
    const object = try pack_runtime_test.build_object(gpa, .x86_64, &.{
        .{ .name = ".text.jsn_runtime_start", .flags = code_flags, .bytes = &code, .alignment = 16 },
        .{ .name = ".text.push_body", .flags = code_flags, .bytes = &code, .alignment = 16 },
        .{ .name = ".text.length_body", .flags = code_flags, .bytes = &code, .alignment = 16 },
        .{ .name = ".text.iterator_body", .flags = code_flags, .bytes = &code, .alignment = 16 },
        .{ .name = ".text.unused_body", .flags = code_flags, .bytes = &code, .alignment = 16 },
        .{ .name = ".data.rel.ro.jsn_weak.member.push:1@array_prototype", .flags = slot_flags, .bytes = &slot, .alignment = 8 },
        .{ .name = ".data.rel.ro.jsn_weak.member.length:2", .flags = slot_flags, .bytes = &slot, .alignment = 8 },
        .{ .name = ".data.rel.ro.jsn_weak.member.@@iterator:3", .flags = slot_flags, .bytes = &slot, .alignment = 8 },
        .{ .name = ".data.rel.ro.jsn_weak.member.unused:4@object_prototype", .flags = slot_flags, .bytes = &slot, .alignment = 8 },
        .{ .name = ".rodata.jsn_symbol_marker.iterator", .flags = pack_runtime_test.rodata_flags, .bytes = "\x03", .alignment = 1 },
        .{ .name = ".rodata.jsn_area_array", .flags = pack_runtime_test.rodata_flags, .bytes = "\x00", .alignment = 1 },
        .{ .name = ".rodata.str1.1", .flags = pack_runtime_test.string_flags, .bytes = "ArrayPrototypeGetLength\x00", .entry_size = 1 },
    }, &.{
        .{ .name = "jsn_runtime_start", .section = 1 },
        .{ .name = "push_body", .section = 2, .binding = 0 },
        .{ .name = "length_body", .section = 3, .binding = 0 },
        .{ .name = "iterator_body", .section = 4, .binding = 0 },
        .{ .name = "unused_body", .section = 5, .binding = 0 },
        .{ .name = "push_slot", .section = 6, .binding = 0, .kind = 1 },
        .{ .name = "length_slot", .section = 7, .binding = 0, .kind = 1 },
        .{ .name = "iterator_slot", .section = 8, .binding = 0, .kind = 1 },
        .{ .name = "unused_slot", .section = 9, .binding = 0, .kind = 1 },
        .{ .name = "jsn_symbol_iterator", .section = 10, .kind = 1 },
        .{ .name = "jsn_global_Array", .section = 11, .kind = 1 },
        .{ .name = "", .section = 12, .binding = 0, .kind = pack_runtime.STT_SECTION },
    }, &.{
        // jsn_runtime_start, as an install, refers to each slot, names the marker of
        // Symbol.iterator, as runtime_state.well_known_symbol does, and leas the string.
        .{ .section = 1, .offset = 0, .type = pack_runtime.R_X86_64_PC32, .symbol = 6, .addend = -4 },
        .{ .section = 1, .offset = 4, .type = pack_runtime.R_X86_64_PC32, .symbol = 7, .addend = -4 },
        .{ .section = 1, .offset = 8, .type = pack_runtime.R_X86_64_PC32, .symbol = 8, .addend = -4 },
        .{ .section = 1, .offset = 12, .type = pack_runtime.R_X86_64_PC32, .symbol = 9, .addend = -4 },
        .{ .section = 1, .offset = 12, .type = pack_runtime.R_X86_64_NONE, .symbol = 10 },
        .{ .section = 1, .offset = 2, .type = pack_runtime.R_X86_64_PC32, .symbol = 12, .addend = -4 },
        // Each slot holds its body's address.
        .{ .section = 6, .offset = 0, .type = pack_runtime.R_X86_64_64, .symbol = 2 },
        .{ .section = 7, .offset = 0, .type = pack_runtime.R_X86_64_64, .symbol = 3 },
        .{ .section = 8, .offset = 0, .type = pack_runtime.R_X86_64_64, .symbol = 4 },
        .{ .section = 9, .offset = 0, .type = pack_runtime.R_X86_64_64, .symbol = 5 },
    });
    defer gpa.free(object);
    var problem: pack_runtime.Problem = .{};
    const bytes = try pack_runtime.pack_object(gpa, object, &problem);
    defer gpa.free(bytes);
    var pack: runtime_pack.RuntimePack = undefined;
    try runtime_pack.read_runtime_pack(bytes, &pack);
    const start = pack.symbols[runtime_pack.find_symbol(&pack, "jsn_runtime_start").?].node;

    var image: runtime_image.RuntimeImage = undefined;
    try runtime_shake.shake_runtime_with_names(gpa, &pack, &.{start}, names, pack.page_size, &image, null);
    defer runtime_shake.free_shaken_image(gpa, &image);
    var kept: [4]bool = undefined;
    for ([_][]const u8{ ".text.push_body", ".text.length_body", ".text.iterator_body", ".text.unused_body" }, &kept) |name, *is_kept| {
        var found: ?usize = null;
        for (0..pack.node_size.len) |node| {
            if (std.mem.eql(u8, runtime_pack.node_name_of(&pack, @intCast(node)), name)) found = node;
        }
        is_kept.* = image.node_addresses[found.?] != runtime_image.not_kept;
    }
    return kept;
}

test "a member is kept when the program names it, a primordial's name names it or its symbol's marker is reached" {
    // push by the program's name, length by ArrayPrototypeGetLength, which starts with the
    // global Array, and @@iterator by the marker of Symbol.iterator; nothing names unused.
    try testing.expectEqual([4]bool{ true, true, true, false }, try shake_members(.{ .names = &.{"push"} }));
    // Without the program's name, push is left out.
    try testing.expectEqual([4]bool{ false, true, true, false }, try shake_members(.{}));
    // A program that can name any property keeps every member.
    try testing.expectEqual([4]bool{ true, true, true, true }, try shake_members(.{ .all = true }));
}

test "a key with a fixed start keeps the members whose names start with it" {
    try testing.expectEqual([4]bool{ true, true, true, false }, try shake_members(.{ .prefixes = &.{"pu"} }));
    try testing.expectEqual([4]bool{ false, true, true, true }, try shake_members(.{ .prefixes = &.{ "x", "unu" } }));
    // A start that is the whole name keeps that member.
    try testing.expectEqual([4]bool{ true, true, true, false }, try shake_members(.{ .prefixes = &.{"push"} }));
    try testing.expectEqual([4]bool{ false, true, true, false }, try shake_members(.{ .prefixes = &.{"pushes"} }));
}

test "a holder's members are kept together" {
    try testing.expectEqual([4]bool{ false, true, true, true }, try shake_members(.{ .holders = &.{"object_prototype"} }));
    try testing.expectEqual([4]bool{ true, true, true, true }, try shake_members(.{ .holders = &.{ "object_prototype", "array_prototype" } }));
    try testing.expectEqual([4]bool{ true, true, true, false }, try shake_members(.{ .holders = &.{"array_prototype"} }));
}
