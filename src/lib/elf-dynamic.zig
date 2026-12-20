//
// Lays out and writes what makes a Linux executable dynamically linked, for a program that
// loads native libraries with node:ffi: the system's dynamic loader then maps the C library
// before the program starts and fills the table of dlopen, dlsym, dlclose and dlerror the
// startup stub passes to the runtime, which loads the libraries through them. An executable
// whose program does not use node:ffi stays static, as elf-header.zig writes it.
//
// The read-only tables go in the first segment after the program headers: the interpreter's
// path, the dynamic symbol table, its strings, a SysV hash table and one R_*_GLOB_DAT
// relocation per import. The writable part goes at the start of the data segment, where the
// linker puts the imports table on macOS too: the imports table, which the relocations fill,
// then the dynamic section the loader reads. docs/ffi.md explains why the executable is made
// dynamic and what it needs on the machine that runs it.
//

const std = @import("std");
const os_imports = @import("os-imports.zig");
const target = @import("target.zig");

const assert = std.debug.assert;
const Processor = target.Processor;

//
// The dynamic loader of glibc on each processor, the interpreter the kernel starts.
//
pub fn interpreter(processor: Processor) []const u8 {
    return switch (processor) {
        .x86_64 => "/lib64/ld-linux-x86-64.so.2",
        .aarch64 => "/lib/ld-linux-aarch64.so.1",
    };
}

//
// The dynamic section's tags, from the ELF specification and glibc's elf.h.
//
const tag = struct {
    const null_entry: u64 = 0;
    const needed: u64 = 1;
    const hash: u64 = 4;
    const string_table: u64 = 5;
    const symbol_table: u64 = 6;
    const rela: u64 = 7;
    const rela_size: u64 = 8;
    const rela_entry: u64 = 9;
    const string_size: u64 = 10;
    const symbol_entry: u64 = 11;
    const debug: u64 = 21;
    const flags: u64 = 30;
    const flags_1: u64 = 0x6ffffffb;
};

//
// DF_BIND_NOW and DF_1_NOW: the loader binds every import before the program starts.
//
const bind_now: u64 = 0x8;
const flag_1_now: u64 = 0x1;

const symbol_size: u64 = 24;
const relocation_size: u64 = 24;
const dynamic_entry_size: u64 = 16;

//
// The number of dynamic symbols: the null symbol, then one per import.
//
const symbol_count: u64 = 1 + os_imports.linux_imports.len;

//
// The dynamic section's entries: the needed libraries, then the twelve tables and flags, and
// the null entry that ends it.
//
const dynamic_entry_count: u64 = os_imports.linux_libraries.len + 12;

//
// The size of the imports table the dynamic loader fills.
//
pub const imports_size: u64 = os_imports.linux_imports.len * 8;

//
// The size of the dynamic section.
//
pub const dynamic_size: u64 = dynamic_entry_count * dynamic_entry_size;

//
// The size of the writable part at the start of the data segment: the imports table, then
// the dynamic section.
//
pub const data_size: u64 = imports_size + dynamic_size;

//
// The size of the dynamic string table: a zero byte, then each library and import name with
// a zero after it.
//
const string_table_size: u64 = blk: {
    var size: u64 = 1;
    for (os_imports.linux_libraries) |name| {
        size += name.len + 1;
    }
    for (os_imports.linux_imports) |name| {
        size += name.len + 1;
    }
    break :blk size;
};

//
// Where the read-only tables go, as distances from `start`, the first byte after the program
// headers.
//
pub const Tables = struct {
    interpreter_offset: u64,
    interpreter_size: u64,
    symbols_offset: u64,
    strings_offset: u64,
    hash_offset: u64,
    relocations_offset: u64,
    end: u64,
};

//
// Lays the read-only tables out from `start`, a file offset that is also a distance from the
// base address.
//
pub fn plan_tables(processor: Processor, start: u64) Tables {
    var offset = std.mem.alignForward(u64, start, 8);
    const path = interpreter(processor);
    const interpreter_offset = offset;
    offset += path.len + 1;
    offset = std.mem.alignForward(u64, offset, 8);
    const symbols_offset = offset;
    offset += symbol_count * symbol_size;
    const strings_offset = offset;
    offset += string_table_size;
    offset = std.mem.alignForward(u64, offset, 8);
    const hash_offset = offset;
    offset += (2 + 1 + symbol_count) * 4;
    offset = std.mem.alignForward(u64, offset, 8);
    const relocations_offset = offset;
    offset += os_imports.linux_imports.len * relocation_size;
    return .{
        .interpreter_offset = interpreter_offset,
        .interpreter_size = path.len + 1,
        .symbols_offset = symbols_offset,
        .strings_offset = strings_offset,
        .hash_offset = hash_offset,
        .relocations_offset = relocations_offset,
        .end = offset,
    };
}

//
// Writes the read-only tables into `headers`, the bytes from the start of the file, laid out
// as `tables`. `imports_address` is where the imports table sits in memory, which each
// relocation names.
//
pub fn write_tables(
    headers: []u8,
    processor: Processor,
    tables: Tables,
    imports_address: u64,
) void {
    assert(headers.len >= tables.end);
    assert(imports_address % 8 == 0);

    const path = interpreter(processor);
    @memcpy(headers[tables.interpreter_offset..][0..path.len], path);
    headers[tables.interpreter_offset + path.len] = 0;

    //
    // The string table, with the name offsets each needed library and symbol refers to.
    //
    const strings = headers[tables.strings_offset..][0..string_table_size];
    strings[0] = 0;
    var string_offset: u64 = 1;
    for (os_imports.linux_libraries) |name| {
        @memcpy(strings[string_offset..][0..name.len], name);
        strings[string_offset + name.len] = 0;
        string_offset += name.len + 1;
    }
    const symbols = headers[tables.symbols_offset..][0 .. symbol_count * symbol_size];
    @memset(symbols, 0);
    for (os_imports.linux_imports, 1..) |name, index| {
        @memcpy(strings[string_offset..][0..name.len], name);
        strings[string_offset + name.len] = 0;
        //
        // An undefined global function: st_name, st_info (STB_GLOBAL << 4 | STT_FUNC), st_other
        // 0, st_shndx 0 (SHN_UNDEF), st_value 0 and st_size 0.
        //
        const symbol = symbols[index * symbol_size ..][0..symbol_size];
        std.mem.writeInt(u32, symbol[0..4], @intCast(string_offset), .little);
        symbol[4] = (1 << 4) | 2;
        string_offset += name.len + 1;
    }
    assert(string_offset == string_table_size);

    //
    // One bucket holding every symbol in a chain, which is a valid SysV hash table whatever
    // the names hash to: nbucket 1, nchain symbol_count, bucket[0] the last symbol and each
    // chain entry the symbol before it.
    //
    const hash = headers[tables.hash_offset..][0 .. (3 + symbol_count) * 4];
    std.mem.writeInt(u32, hash[0..4], 1, .little);
    std.mem.writeInt(u32, hash[4..8], @intCast(symbol_count), .little);
    std.mem.writeInt(u32, hash[8..12], @intCast(symbol_count - 1), .little);
    var chain_index: u64 = 0;
    while (chain_index < symbol_count) : (chain_index += 1) {
        const previous: u32 = if (chain_index == 0) 0 else @intCast(chain_index - 1);
        std.mem.writeInt(u32, hash[12 + chain_index * 4 ..][0..4], previous, .little);
    }

    const relocation_type: u64 = switch (processor) {
        .x86_64 => 6,
        .aarch64 => 1025,
    };
    for (0..os_imports.linux_imports.len) |index| {
        const relocation = headers[tables.relocations_offset + index * relocation_size ..][0..relocation_size];
        std.mem.writeInt(u64, relocation[0..8], imports_address + index * 8, .little);
        std.mem.writeInt(u64, relocation[8..16], ((index + 1) << 32) | relocation_type, .little);
        std.mem.writeInt(u64, relocation[16..24], 0, .little);
    }
}

//
// Writes the writable part into `data`, data_size bytes at the start of the data segment:
// the imports table, zero until the loader fills it, then the dynamic section, whose table
// addresses are `base` plus the offsets of `tables`.
//
pub fn write_data(data: []u8, base: u64, tables: Tables) void {
    assert(data.len >= data_size);

    @memset(data[0..data_size], 0);
    const entries = data[imports_size..][0..dynamic_size];
    var index: u64 = 0;
    const add = struct {
        fn entry(list: []u8, at: *u64, kind: u64, value: u64) void {
            std.mem.writeInt(u64, list[at.* * dynamic_entry_size ..][0..8], kind, .little);
            std.mem.writeInt(u64, list[at.* * dynamic_entry_size + 8 ..][0..8], value, .little);
            at.* += 1;
        }
    }.entry;
    var string_offset: u64 = 1;
    for (os_imports.linux_libraries) |name| {
        add(entries, &index, tag.needed, string_offset);
        string_offset += name.len + 1;
    }
    add(entries, &index, tag.hash, base + tables.hash_offset);
    add(entries, &index, tag.string_table, base + tables.strings_offset);
    add(entries, &index, tag.symbol_table, base + tables.symbols_offset);
    add(entries, &index, tag.string_size, string_table_size);
    add(entries, &index, tag.symbol_entry, symbol_size);
    add(entries, &index, tag.rela, base + tables.relocations_offset);
    add(entries, &index, tag.rela_size, os_imports.linux_imports.len * relocation_size);
    add(entries, &index, tag.rela_entry, relocation_size);
    add(entries, &index, tag.flags, bind_now);
    add(entries, &index, tag.flags_1, flag_1_now);
    add(entries, &index, tag.debug, 0);
    add(entries, &index, tag.null_entry, 0);
    assert(index == dynamic_entry_count);
}

test {
    _ = @import("elf-dynamic.test.zig");
}
