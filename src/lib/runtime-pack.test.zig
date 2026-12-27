//
// Tests of runtime-pack: reading a package and refusing bytes that are not one.
//

const std = @import("std");
const pack_runtime_test = @import("../pack-runtime.test.zig");
const runtime_pack = @import("runtime-pack.zig");

const testing = std.testing;

test "a package that is too short or has the wrong magic is refused" {
    var pack: runtime_pack.RuntimePack = undefined;
    try testing.expectError(error.InvalidRuntimePack, runtime_pack.read_runtime_pack("jsn", &pack));
    var bytes: [64]u8 = @splat(0);
    try testing.expectError(error.InvalidRuntimePack, runtime_pack.read_runtime_pack(&bytes, &pack));
}

test "a package with a wrong processor, page size or count is refused" {
    const gpa = testing.allocator;
    var pack: runtime_pack.RuntimePack = undefined;
    const bytes = try pack_runtime_test.pack_x86_64_object(gpa, &pack);
    defer gpa.free(bytes);
    const copy = try gpa.dupe(u8, bytes);
    defer gpa.free(copy);
    var header = std.mem.bytesToValue(runtime_pack.Header, copy[0..@sizeOf(runtime_pack.Header)]);

    var changed = header;
    changed.processor = 7;
    @memcpy(copy[0..@sizeOf(runtime_pack.Header)], std.mem.asBytes(&changed));
    try testing.expectError(error.InvalidRuntimePack, runtime_pack.read_runtime_pack(copy, &pack));

    changed = header;
    changed.page_size = 3000;
    @memcpy(copy[0..@sizeOf(runtime_pack.Header)], std.mem.asBytes(&changed));
    try testing.expectError(error.InvalidRuntimePack, runtime_pack.read_runtime_pack(copy, &pack));

    changed = header;
    changed.edge_count += 1;
    @memcpy(copy[0..@sizeOf(runtime_pack.Header)], std.mem.asBytes(&changed));
    try testing.expectError(error.InvalidRuntimePack, runtime_pack.read_runtime_pack(copy, &pack));

    changed = header;
    changed.relocation_count += 1;
    @memcpy(copy[0..@sizeOf(runtime_pack.Header)], std.mem.asBytes(&changed));
    try testing.expectError(error.InvalidRuntimePack, runtime_pack.read_runtime_pack(copy, &pack));

    changed = header;
    changed.content_size += 1 << 20;
    @memcpy(copy[0..@sizeOf(runtime_pack.Header)], std.mem.asBytes(&changed));
    try testing.expectError(error.InvalidRuntimePack, runtime_pack.read_runtime_pack(copy, &pack));

    header.reserved[0] = 0;
    @memcpy(copy[0..@sizeOf(runtime_pack.Header)], std.mem.asBytes(&header));
    try runtime_pack.read_runtime_pack(copy, &pack);
}

test "node_info_of packs a kind and an alignment that the readers give back" {
    const gpa = testing.allocator;
    var pack: runtime_pack.RuntimePack = undefined;
    const bytes = try pack_runtime_test.pack_x86_64_object(gpa, &pack);
    defer gpa.free(bytes);
    const info = runtime_pack.node_info_of(.data, 64);
    try testing.expectEqual(@as(u32, 2 | 6 << 2), info);
    try testing.expectEqual(@as(u64, 8), runtime_pack.node_alignment_of(&pack, 5));
    try testing.expectEqual(@as(u64, 24), runtime_pack.next_array_offset(17, 0));
    try testing.expectEqualStrings("jsn_counter", runtime_pack.name_at(&pack, pack.symbols[0].name));
}
