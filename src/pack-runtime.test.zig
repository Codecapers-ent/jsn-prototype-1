//
// Tests of pack-runtime: packing a small relocatable object built here in memory, and the
// refusals of objects the linker could not place. The object builder is a fixture the tests of
// runtime-pack.zig, runtime-shake.zig and runtime-report.zig use too.
//

const std = @import("std");
const pack_runtime = @import("pack-runtime.zig");
const runtime_pack = @import("lib/runtime-pack.zig");
const target_module = @import("lib/target.zig");

const testing = std.testing;
const Allocator = std.mem.Allocator;
const Processor = target_module.Processor;

//
// One section of a test object.
//
pub const TestSection = struct {
    name: []const u8,
    type: u32 = pack_runtime.SHT_PROGBITS,
    flags: u64,
    bytes: []const u8 = &.{},
    size: u64 = 0,
    alignment: u64 = 1,
    entry_size: u64 = 0,
};

//
// One symbol of a test object: `section` is the index into the object's sections, counted from
// 1, or 0 for an undefined symbol.
//
pub const TestSymbol = struct {
    name: []const u8,
    section: u16,
    value: u64 = 0,
    binding: u8 = pack_runtime.STB_GLOBAL,
    kind: u8 = 2,
};

//
// One relocation of a test object: of section `section`, counted from 1, against symbol
// `symbol`, counted from 1.
//
pub const TestRelocation = struct {
    section: u16,
    offset: u64,
    type: u32,
    symbol: u32,
    addend: i64 = 0,
};

//
// Builds a relocatable ELF object for `processor` from `sections`, `symbols` and `relocations`,
// with a symbol table, a string table and a section name table after the sections, and one
// relocation section per section that has relocations. The caller owns the bytes.
//
pub fn build_object(
    gpa: Allocator,
    processor: Processor,
    sections: []const TestSection,
    symbols: []const TestSymbol,
    relocations: []const TestRelocation,
) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    try out.appendNTimes(gpa, 0, @sizeOf(pack_runtime.FileHeader));

    var section_names: std.ArrayList(u8) = .empty;
    defer section_names.deinit(gpa);
    try section_names.append(gpa, 0);
    var headers: std.ArrayList(pack_runtime.SectionHeader) = .empty;
    defer headers.deinit(gpa);
    try headers.append(gpa, std.mem.zeroes(pack_runtime.SectionHeader));

    for (sections) |section| {
        const offset = out.items.len;
        try out.appendSlice(gpa, section.bytes);
        try headers.append(gpa, .{
            .name = @intCast(section_names.items.len),
            .type = section.type,
            .flags = section.flags,
            .addr = 0,
            .offset = offset,
            .size = if (section.type == pack_runtime.SHT_NOBITS) section.size else section.bytes.len,
            .link = 0,
            .info = 0,
            .addralign = section.alignment,
            .entsize = section.entry_size,
        });
        try section_names.appendSlice(gpa, section.name);
        try section_names.append(gpa, 0);
    }

    // The symbol table: the null symbol, then each symbol.
    var names: std.ArrayList(u8) = .empty;
    defer names.deinit(gpa);
    try names.append(gpa, 0);
    try pad(gpa, &out, 8);
    const symbols_offset = out.items.len;
    try out.appendSlice(gpa, std.mem.asBytes(&std.mem.zeroes(pack_runtime.RawSymbol)));
    for (symbols) |symbol| {
        const raw: pack_runtime.RawSymbol = .{
            .name = @intCast(names.items.len),
            .info = symbol.binding << 4 | symbol.kind,
            .other = 0,
            .shndx = symbol.section,
            .value = symbol.value,
            .size = 0,
        };
        try out.appendSlice(gpa, std.mem.asBytes(&raw));
        try names.appendSlice(gpa, symbol.name);
        try names.append(gpa, 0);
    }
    const symbol_table_index: u32 = @intCast(headers.items.len);
    try headers.append(gpa, .{
        .name = @intCast(section_names.items.len),
        .type = pack_runtime.SHT_SYMTAB,
        .flags = 0,
        .addr = 0,
        .offset = symbols_offset,
        .size = (symbols.len + 1) * @sizeOf(pack_runtime.RawSymbol),
        .link = symbol_table_index + 1,
        .info = 1,
        .addralign = 8,
        .entsize = @sizeOf(pack_runtime.RawSymbol),
    });
    try section_names.appendSlice(gpa, ".symtab\x00");
    const strings_offset = out.items.len;
    try out.appendSlice(gpa, names.items);
    try headers.append(gpa, .{
        .name = @intCast(section_names.items.len),
        .type = 3,
        .flags = 0,
        .addr = 0,
        .offset = strings_offset,
        .size = names.items.len,
        .link = 0,
        .info = 0,
        .addralign = 1,
        .entsize = 0,
    });
    try section_names.appendSlice(gpa, ".strtab\x00");

    // One relocation section per section with relocations.
    for (sections, 1..) |_, index| {
        var count: usize = 0;
        try pad(gpa, &out, 8);
        const offset = out.items.len;
        for (relocations) |relocation| {
            if (relocation.section != index) continue;
            const raw: pack_runtime.RawRela = .{
                .offset = relocation.offset,
                .info = @as(u64, relocation.symbol) << 32 | relocation.type,
                .addend = relocation.addend,
            };
            try out.appendSlice(gpa, std.mem.asBytes(&raw));
            count += 1;
        }
        if (count == 0) continue;
        try headers.append(gpa, .{
            .name = @intCast(section_names.items.len),
            .type = pack_runtime.SHT_RELA,
            .flags = 0,
            .addr = 0,
            .offset = offset,
            .size = count * @sizeOf(pack_runtime.RawRela),
            .link = symbol_table_index,
            .info = @intCast(index),
            .addralign = 8,
            .entsize = @sizeOf(pack_runtime.RawRela),
        });
        try section_names.appendSlice(gpa, ".rela\x00");
    }

    const shstrtab_index: u16 = @intCast(headers.items.len);
    try headers.append(gpa, .{
        .name = @intCast(section_names.items.len),
        .type = 3,
        .flags = 0,
        .addr = 0,
        .offset = 0,
        .size = 0,
        .link = 0,
        .info = 0,
        .addralign = 1,
        .entsize = 0,
    });
    try section_names.appendSlice(gpa, ".shstrtab\x00");
    headers.items[shstrtab_index].offset = out.items.len;
    headers.items[shstrtab_index].size = section_names.items.len;
    try out.appendSlice(gpa, section_names.items);

    try pad(gpa, &out, 8);
    const headers_offset = out.items.len;
    try out.appendSlice(gpa, std.mem.sliceAsBytes(headers.items));
    const header: pack_runtime.FileHeader = .{
        .ident = .{ 0x7f, 'E', 'L', 'F', 2, 1, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0 },
        .type = pack_runtime.ET_REL,
        .machine = switch (processor) {
            .x86_64 => pack_runtime.EM_X86_64,
            .aarch64 => pack_runtime.EM_AARCH64,
        },
        .version = 1,
        .entry = 0,
        .phoff = 0,
        .shoff = headers_offset,
        .flags = 0,
        .ehsize = @sizeOf(pack_runtime.FileHeader),
        .phentsize = 0,
        .phnum = 0,
        .shentsize = @sizeOf(pack_runtime.SectionHeader),
        .shnum = @intCast(headers.items.len),
        .shstrndx = shstrtab_index,
    };
    @memcpy(out.items[0..@sizeOf(pack_runtime.FileHeader)], std.mem.asBytes(&header));
    return out.toOwnedSlice(gpa);
}

//
// Pads `out` with zeros to a multiple of `alignment`.
//
fn pad(gpa: Allocator, out: *std.ArrayList(u8), alignment: usize) !void {
    const padded = std.mem.alignForward(usize, out.items.len, alignment);
    try out.appendNTimes(gpa, 0, padded - out.items.len);
}

//
// The section flags of code, read-only data, mergeable strings and writable data.
//
pub const code_flags = pack_runtime.SHF_ALLOC | pack_runtime.SHF_EXECINSTR;
pub const rodata_flags = pack_runtime.SHF_ALLOC;
pub const string_flags = pack_runtime.SHF_ALLOC | pack_runtime.SHF_MERGE | pack_runtime.SHF_STRINGS;
pub const data_flags = pack_runtime.SHF_ALLOC | pack_runtime.SHF_WRITE;

//
// The x86_64 test object: jsn_runtime_start (1) calls helper (2) and loads the second string,
// jsn_unused (3) calls nothing, a table (4) holds the address of helper, the strings section (5)
// holds "one" and "two", a bss counter (6), and a weak undefined symbol reached through a
// global offset table. Its symbols are 1 jsn_runtime_start, 2 helper, 3 jsn_unused, 4 table,
// 5 the strings' section symbol, 6 jsn_counter, 7 weak, 8 jsn_table.
//
pub fn build_x86_64_object(gpa: Allocator) ![]u8 {
    const code = [_]u8{0x90} ** 16;
    return build_object(gpa, .x86_64, &.{
        .{ .name = ".text.jsn_runtime_start", .flags = code_flags, .bytes = &code, .alignment = 16 },
        .{ .name = ".text.helper", .flags = code_flags, .bytes = &code, .alignment = 16 },
        .{ .name = ".text.jsn_unused", .flags = code_flags, .bytes = &code, .alignment = 16 },
        .{ .name = ".data.rel.ro.table", .flags = data_flags, .bytes = &([_]u8{0} ** 8), .alignment = 8 },
        .{ .name = ".rodata.str1.1", .flags = string_flags, .bytes = "one\x00two\x00", .entry_size = 1 },
        .{ .name = ".bss.jsn_counter", .type = pack_runtime.SHT_NOBITS, .flags = data_flags, .size = 8, .alignment = 8 },
    }, &.{
        .{ .name = "jsn_runtime_start", .section = 1 },
        .{ .name = "helper", .section = 2, .binding = 0 },
        .{ .name = "jsn_unused", .section = 3 },
        .{ .name = "table", .section = 4, .binding = 0, .kind = 1 },
        .{ .name = "", .section = 5, .binding = 0, .kind = pack_runtime.STT_SECTION },
        .{ .name = "jsn_counter", .section = 6, .kind = 1 },
        .{ .name = "weak", .section = 0, .binding = pack_runtime.STB_WEAK },
        .{ .name = "jsn_table", .section = 4, .kind = 1 },
    }, &.{
        // jsn_runtime_start: call helper, lea the second string, a NONE marker, mov weak@GOTPCREL,
        // and a call of the weak symbol.
        .{ .section = 1, .offset = 1, .type = pack_runtime.R_X86_64_PLT32, .symbol = 2, .addend = -4 },
        .{ .section = 1, .offset = 5, .type = pack_runtime.R_X86_64_PC32, .symbol = 5, .addend = 4 - 4 },
        .{ .section = 1, .offset = 5, .type = pack_runtime.R_X86_64_NONE, .symbol = 2 },
        .{ .section = 1, .offset = 9, .type = pack_runtime.R_X86_64_REX_GOTPCRELX, .symbol = 7, .addend = -4 },
        .{ .section = 1, .offset = 12, .type = pack_runtime.R_X86_64_PLT32, .symbol = 7, .addend = -4 },
        // jsn_unused stores to the counter.
        .{ .section = 3, .offset = 2, .type = pack_runtime.R_X86_64_PC32, .symbol = 6, .addend = -4 },
        // The table holds helper's address.
        .{ .section = 4, .offset = 0, .type = pack_runtime.R_X86_64_64, .symbol = 2 },
    });
}

//
// Packs the x86_64 test object and reads the package into `pack`. The caller frees the returned
// bytes, which `pack` borrows.
//
pub fn pack_x86_64_object(gpa: Allocator, pack: *runtime_pack.RuntimePack) ![]u8 {
    const object = try build_x86_64_object(gpa);
    defer gpa.free(object);
    var problem: pack_runtime.Problem = .{};
    const bytes = try pack_runtime.pack_object(gpa, object, &problem);
    errdefer gpa.free(bytes);
    try runtime_pack.read_runtime_pack(bytes, pack);
    return bytes;
}

test "bytes that are not a relocatable ELF object are refused" {
    var problem: pack_runtime.Problem = .{};
    try testing.expectError(error.InvalidObject, pack_runtime.pack_object(testing.allocator, "not an object", &problem));
    var header = [_]u8{0} ** @sizeOf(pack_runtime.FileHeader);
    try testing.expectError(error.InvalidObject, pack_runtime.pack_object(testing.allocator, &header, &problem));
    try testing.expectEqualStrings("not a 64-bit little-endian relocatable ELF object", problem.message);
}

test "an object packs into nodes in layout order with its strings split" {
    const gpa = testing.allocator;
    var pack: runtime_pack.RuntimePack = undefined;
    const bytes = try pack_x86_64_object(gpa, &pack);
    defer gpa.free(bytes);

    try testing.expectEqual(Processor.x86_64, pack.processor);
    try testing.expectEqual(pack_runtime.x86_64_page_size, pack.page_size);
    // Two strings, three functions, the table, the GOT slot of `weak` and the bss counter.
    try testing.expectEqual(@as(usize, 8), pack.node_size.len);
    try testing.expectEqual(runtime_pack.NodeKind.rodata, runtime_pack.node_kind_of(&pack, 0));
    try testing.expectEqualStrings("one\x00", runtime_pack.node_bytes(&pack, 0));
    try testing.expectEqualStrings("two\x00", runtime_pack.node_bytes(&pack, 1));
    try testing.expectEqualStrings(".rodata.str1.1#4", runtime_pack.node_name_of(&pack, 1));
    try testing.expectEqual(runtime_pack.NodeKind.code, runtime_pack.node_kind_of(&pack, 2));
    try testing.expectEqualStrings(".text.jsn_runtime_start", runtime_pack.node_name_of(&pack, 2));
    try testing.expectEqual(@as(u64, 16), runtime_pack.node_alignment_of(&pack, 2));
    try testing.expectEqual(runtime_pack.NodeKind.data, runtime_pack.node_kind_of(&pack, 5));
    try testing.expectEqualStrings("got:weak", runtime_pack.node_name_of(&pack, 6));
    try testing.expectEqual(runtime_pack.NodeKind.bss, runtime_pack.node_kind_of(&pack, 7));
    try testing.expectEqual(@as(u32, 8), pack.node_size[7]);

    // jsn_runtime_start: helper, the second string, the GOT slot and the weak call; the NONE
    // marker changes nothing and is left out.
    const relocations = runtime_pack.node_relocations_of(&pack, 2);
    try testing.expectEqual(@as(usize, 4), relocations.len);
    try testing.expectEqual(@as(u32, 3), relocations[0].target);
    try testing.expectEqual(@as(i32, -4), relocations[0].addend);
    try testing.expectEqual(@as(u32, 1), relocations[1].target);
    try testing.expectEqual(@as(i32, -4), relocations[1].addend);
    try testing.expectEqual(@as(u32, 6), relocations[2].target);
    try testing.expectEqual(runtime_pack.no_node, relocations[3].target);
    const edges = runtime_pack.node_edges_of(&pack, 2);
    try testing.expectEqual(@as(usize, 3), edges.len);
    // The GOT slot of an undefined weak symbol stays zero and refers to nothing.
    try testing.expectEqual(@as(usize, 0), runtime_pack.node_relocations_of(&pack, 6).len);
    try testing.expectEqual(@as(usize, 0), runtime_pack.node_relocations_of(&pack, 0).len);
    // The table's absolute address of helper.
    const table = runtime_pack.node_relocations_of(&pack, 5);
    try testing.expectEqual(@as(usize, 1), table.len);
    try testing.expectEqual(@intFromEnum(runtime_pack.RelocationKind.absolute64), table[0].kind);

    // Exported symbols, sorted, local and undefined ones left out.
    try testing.expectEqual(@as(usize, 4), pack.symbols.len);
    try testing.expectEqualStrings("jsn_counter", runtime_pack.name_at(&pack, pack.symbols[0].name));
    try testing.expectEqual(@as(?u32, 1), runtime_pack.find_symbol(&pack, "jsn_runtime_start"));
    try testing.expectEqual(@as(?u32, null), runtime_pack.find_symbol(&pack, "helper"));
    try testing.expectEqual(@as(?u32, null), runtime_pack.find_symbol(&pack, "weak"));
    try testing.expectEqual(@as(u32, 2), pack.symbols[runtime_pack.find_symbol(&pack, "jsn_runtime_start").?].node);
}

test "an aarch64 object packs its relocation kinds" {
    const gpa = testing.allocator;
    const code = [_]u8{0} ** 32;
    const object = try build_object(gpa, .aarch64, &.{
        .{ .name = ".text.jsn_runtime_start", .flags = code_flags, .bytes = &code, .alignment = 4 },
        .{ .name = ".rodata.value", .flags = rodata_flags, .bytes = "12345678", .alignment = 8 },
    }, &.{
        .{ .name = "jsn_runtime_start", .section = 1 },
        .{ .name = "value", .section = 2, .binding = 0, .kind = 1 },
    }, &.{
        .{ .section = 1, .offset = 0, .type = pack_runtime.R_AARCH64_ADR_PREL_PG_HI21, .symbol = 2 },
        .{ .section = 1, .offset = 4, .type = pack_runtime.R_AARCH64_ADD_ABS_LO12_NC, .symbol = 2 },
        .{ .section = 1, .offset = 8, .type = pack_runtime.R_AARCH64_LDST64_ABS_LO12_NC, .symbol = 2 },
        .{ .section = 1, .offset = 12, .type = pack_runtime.R_AARCH64_CALL26, .symbol = 1 },
        .{ .section = 1, .offset = 16, .type = pack_runtime.R_AARCH64_JUMP26, .symbol = 1 },
        .{ .section = 1, .offset = 20, .type = pack_runtime.R_AARCH64_PREL32, .symbol = 2 },
        .{ .section = 1, .offset = 24, .type = pack_runtime.R_AARCH64_LDST8_ABS_LO12_NC, .symbol = 2 },
        .{ .section = 1, .offset = 28, .type = pack_runtime.R_AARCH64_NONE_WITHDRAWN, .symbol = 2 },
    });
    defer gpa.free(object);
    var problem: pack_runtime.Problem = .{};
    const bytes = try pack_runtime.pack_object(gpa, object, &problem);
    defer gpa.free(bytes);
    var pack: runtime_pack.RuntimePack = undefined;
    try runtime_pack.read_runtime_pack(bytes, &pack);
    try testing.expectEqual(pack_runtime.aarch64_page_size, pack.page_size);
    const relocations = runtime_pack.node_relocations_of(&pack, 1);
    try testing.expectEqual(@as(usize, 7), relocations.len);
    const kinds = [_]runtime_pack.RelocationKind{ .aarch64_page21, .aarch64_add_lo12, .aarch64_load_store64_lo12, .aarch64_branch26, .aarch64_branch26, .aarch64_prel32, .aarch64_load_store8_lo12 };
    for (relocations, kinds) |relocation, kind| {
        try testing.expectEqual(@intFromEnum(kind), relocation.kind);
    }
}

test "objects the linker could not place are refused with a reason" {
    const gpa = testing.allocator;
    var problem: pack_runtime.Problem = .{};
    const code = [_]u8{0} ** 8;

    // An undefined symbol that is not weak.
    const undefined_object = try build_object(gpa, .x86_64, &.{
        .{ .name = ".text.a", .flags = code_flags, .bytes = &code },
    }, &.{
        .{ .name = "missing", .section = 0 },
    }, &.{
        .{ .section = 1, .offset = 0, .type = pack_runtime.R_X86_64_PLT32, .symbol = 1, .addend = -4 },
    });
    defer gpa.free(undefined_object);
    try testing.expectError(error.InvalidObject, pack_runtime.pack_object(gpa, undefined_object, &problem));
    try testing.expectEqualStrings("missing", problem.name);

    // A relocation kind the linker does not apply.
    const kind_object = try build_object(gpa, .x86_64, &.{
        .{ .name = ".text.a", .flags = code_flags, .bytes = &code },
    }, &.{
        .{ .name = "a", .section = 1 },
    }, &.{
        .{ .section = 1, .offset = 0, .type = 24, .symbol = 1 },
    });
    defer gpa.free(kind_object);
    try testing.expectError(error.InvalidObject, pack_runtime.pack_object(gpa, kind_object, &problem));
    try testing.expectEqualStrings(".text.a", problem.name);

    // Thread-local data.
    const tls_object = try build_object(gpa, .x86_64, &.{
        .{ .name = ".tdata", .flags = data_flags | pack_runtime.SHF_TLS, .bytes = &code },
    }, &.{}, &.{});
    defer gpa.free(tls_object);
    try testing.expectError(error.InvalidObject, pack_runtime.pack_object(gpa, tls_object, &problem));

    // A symbol exported twice.
    const twice_object = try build_object(gpa, .x86_64, &.{
        .{ .name = ".text.a", .flags = code_flags, .bytes = &code },
    }, &.{
        .{ .name = "a", .section = 1 },
        .{ .name = "a", .section = 1 },
    }, &.{});
    defer gpa.free(twice_object);
    try testing.expectError(error.InvalidObject, pack_runtime.pack_object(gpa, twice_object, &problem));

    // A processor the linker has no runtime for.
    const other_object = try build_object(gpa, .x86_64, &.{}, &.{}, &.{});
    defer gpa.free(other_object);
    other_object[18] = 3;
    try testing.expectError(error.InvalidObject, pack_runtime.pack_object(gpa, other_object, &problem));
}

test "string_starts finds each string of a section of strings" {
    const gpa = testing.allocator;
    var problem: pack_runtime.Problem = .{};
    const starts = try pack_runtime.string_starts(gpa, "a\x00bc\x00\x00d", 1, &problem, "");
    defer gpa.free(starts);
    try testing.expectEqualSlices(u32, &.{ 0, 2, 5, 6 }, starts);
    const wide = try pack_runtime.string_starts(gpa, "a\x00\x00\x00b\x00", 2, &problem, "");
    defer gpa.free(wide);
    try testing.expectEqualSlices(u32, &.{ 0, 4 }, wide);
    try testing.expectError(error.InvalidObject, pack_runtime.string_starts(gpa, "abc", 2, &problem, "odd"));
}

test "relocation_kind_of and got_relocation_kind_of map the ELF types" {
    try testing.expectEqual(runtime_pack.RelocationKind.x86_64_pc32, pack_runtime.relocation_kind_of(.x86_64, pack_runtime.R_X86_64_PC32).?);
    try testing.expectEqual(@as(?runtime_pack.RelocationKind, null), pack_runtime.relocation_kind_of(.x86_64, 99));
    try testing.expectEqual(@as(?runtime_pack.RelocationKind, null), pack_runtime.relocation_kind_of(.aarch64, 99));
    try testing.expectEqual(runtime_pack.RelocationKind.aarch64_load_store64_lo12, pack_runtime.got_relocation_kind_of(.aarch64, pack_runtime.R_AARCH64_LD64_GOT_LO12_NC).?);
    try testing.expect(pack_runtime.is_got_relocation(.x86_64, pack_runtime.R_X86_64_GOTPCREL));
    try testing.expect(!pack_runtime.is_got_relocation(.aarch64, pack_runtime.R_AARCH64_CALL26));
    try testing.expect(pack_runtime.is_none_relocation(.aarch64, pack_runtime.R_AARCH64_NONE));
    try testing.expect(!pack_runtime.is_none_relocation(.x86_64, pack_runtime.R_X86_64_64));
}
