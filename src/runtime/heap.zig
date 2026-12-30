//
// Allocates the cells of the garbage-collected heap: every string, symbol, BigInt, object,
// property table, value array and environment. Cells never move. Small cells come from 64 KiB
// blocks of one cell size each, cut from 1 MiB chunks; a block's header gives the cell size, so a
// pointer anywhere into a cell finds the cell, which conservative stack scanning needs. Cells
// over the largest size class are mapped one at a time. The collector in gc.zig marks live cells;
// sweep_heap here frees the rest and puts them back on the free lists.
//

const std = @import("std");
const gc = @import("gc.zig");
const platform_module = @import("platform.zig");
const runtime_state = @import("runtime-state.zig");
const system_memory = @import("system-memory.zig");

const assert = std.debug.assert;
const Runtime = runtime_state.Runtime;

//
// What a cell holds, in the first byte of its header.
//
pub const CellKind = enum(u8) {
    free = 0,
    string = 1,
    rope = 2,
    symbol = 3,
    bigint = 4,
    object = 5,
    property_table = 6,
    value_array = 7,
    environment = 8,
    byte_array = 9,
};

//
// The first word of every cell.
//
pub const CellHeader = packed struct(u64) {
    //
    // What the cell holds.
    //
    kind: CellKind,

    //
    // Set by the collector on a cell it found reachable, cleared by the sweep.
    //
    marked: bool,

    //
    // Set on a cell mapped by itself rather than cut from a block.
    //
    large: bool,

    //
    // Bits the cell's kind uses: a string's storage and interning, for example.
    //
    kind_bits: u6,

    //
    // The object class of an object cell.
    //
    class: u8,

    //
    // Bits the object class uses.
    //
    reserved: u8,

    //
    // The object flags of an object cell, or a count for other kinds.
    //
    flags: u32,
};

//
// The size of a block of small cells and its alignment, so a block is found from any address in
// it by clearing the low bits.
//
pub const block_length: u64 = 64 * 1024;

//
// The size of a chunk the heap maps at a time, cut into blocks.
//
pub const chunk_length: u64 = 1024 * 1024;

//
// The bytes at the start of a block that hold its header.
//
pub const block_header_length: u64 = 64;

//
// How many size classes there are: 16 to 128 bytes in steps of 16, then four steps between
// each power of two, up to largest_small_cell.
//
pub const size_class_count: u32 = 36;

//
// The largest cell cut from a block; larger cells are mapped by themselves.
//
pub const largest_small_cell: u64 = 16 * 1024;

//
// The fewest bytes allocated between collections, so a small program never collects.
//
pub const minimum_collection_threshold: u64 = 8 * 1024 * 1024;

//
// Every how many allocations the stress version of the runtime collects first, or 0 in every
// other build: -Dgc-stress sets it in the runtime package (runtime.gc_stress_interval), and the
// unit tests and the compiler, whose root has no such declaration, never stress.
//
pub const stress_interval: u32 = if (@hasDecl(@import("root"), "gc_stress_interval")) @import("root").gc_stress_interval else 0;

//
// The byte the stress version writes over every cell a sweep frees, past the two words the free
// list uses, so code that still reads a freed cell reads values that are no values: a pointer
// made of these bytes is in no cell, and a number made of them is a NaN the runtime never makes.
//
pub const stress_spoil_byte: u8 = 0xa5;

comptime {
    assert(block_length % platform_module.mapping_granularity == 0);
    assert(chunk_length % block_length == 0);
    assert(@sizeOf(BlockHeader) <= block_header_length);
}

//
// The header at the start of each block of small cells.
//
pub const BlockHeader = extern struct {
    //
    // The size of the block's cells, or 0 while the block is unused.
    //
    cell_size: u64,

    //
    // How many cells the block holds.
    //
    cell_count: u64,

    //
    // The size class of the cells.
    //
    size_class: u64,

    //
    // The next block of the same size class, or of the unused blocks, or 0.
    //
    next_block: u64,
};

//
// A large cell: where it is mapped and how long the mapping is.
//
pub const LargeCell = struct {
    address: u64,
    length: u64,
};

//
// The heap's state, part of the Runtime.
//
pub const Heap = struct {
    //
    // For each size class, the first free cell, whose second word holds the next, or 0.
    //
    free_lists: [size_class_count]u64,

    //
    // For each size class, the first of its blocks, linked through next_block.
    //
    class_blocks: [size_class_count]u64,

    //
    // The first unused block, linked through next_block.
    //
    unused_blocks: u64,

    //
    // The start of every chunk's aligned blocks, sorted, so an address is found in a chunk by
    // binary search. Each chunk's mapping starts at the matching entry of chunk_mappings.
    //
    chunk_starts: std.ArrayList(u64),

    //
    // The address of each chunk's mapping, in the order of chunk_starts.
    //
    chunk_mappings: std.ArrayList(u64),

    //
    // Every large cell, sorted by address.
    //
    large_cells: std.ArrayList(LargeCell),

    //
    // Bytes allocated since the last collection.
    //
    bytes_since_collection: u64,

    //
    // The bytes since the last collection that start the next one.
    //
    collection_threshold: u64,

    //
    // The bytes of live cells the last collection found.
    //
    live_bytes: u64,

    //
    // How many collections have run, for tests.
    //
    collection_count: u64,

    //
    // The bytes of every cell allocated since the heap was made, counted at the size each
    // allocation asked for, which v8.getHeapStatistics reports as total_allocated_bytes.
    //
    total_allocated_bytes: u64,

    //
    // Set while a collection runs, so nothing allocates during it.
    //
    collecting: bool,

    //
    // Allocations left before the stress version collects again (stress_interval).
    //
    stress_countdown: u32,

    //
    // Set while collect_garbage binds cleanup jobs and calls the GC hook after the sweep, whose
    // allocations the stress version lets through without a collection inside the collection.
    //
    stress_paused: bool,
};

//
// Makes `heap` empty.
//
pub fn init_heap(heap: *Heap) void {
    heap.* = .{
        .free_lists = @splat(0),
        .class_blocks = @splat(0),
        .unused_blocks = 0,
        .chunk_starts = .empty,
        .chunk_mappings = .empty,
        .large_cells = .empty,
        .bytes_since_collection = 0,
        .collection_threshold = minimum_collection_threshold,
        .live_bytes = 0,
        .collection_count = 0,
        .total_allocated_bytes = 0,
        .collecting = false,
        .stress_countdown = stress_interval,
        .stress_paused = false,
    };
    assert(heap.free_lists[0] == 0);
}

//
// Unmaps every chunk and large cell and frees the heap's lists, when a test's runtime ends.
//
pub fn deinit_heap(rt: *Runtime) void {
    const heap = &rt.heap;
    const gpa = runtime_state.system_allocator(rt);
    __deinit_heap_finalize_all(rt);
    for (heap.chunk_mappings.items) |mapping| {
        platform_module.unmap_pages(&rt.platform, @ptrFromInt(mapping), chunk_length + block_length);
    }
    for (heap.large_cells.items) |large| {
        platform_module.unmap_pages(&rt.platform, @ptrFromInt(large.address), large.length);
    }
    heap.chunk_starts.deinit(gpa);
    heap.chunk_mappings.deinit(gpa);
    heap.large_cells.deinit(gpa);
    init_heap(heap);
}

//
// Runs gc.finalize_cell on every cell still in use, small and large, as the sweep does on the cells
// it frees, so what live objects hold outside the heap, a native resource's memory or a coroutine's
// stack, is given back before the heap goes.
//
pub fn __deinit_heap_finalize_all(rt: *Runtime) void {
    const heap = &rt.heap;
    for (0..size_class_count) |size_class| {
        var block = heap.class_blocks[size_class];
        while (block != 0) {
            const header: *const BlockHeader = @ptrFromInt(block);
            var index: u64 = 0;
            while (index < header.cell_count) : (index += 1) {
                const cell = block + block_header_length + index * header.cell_size;
                const cell_header: *const CellHeader = @ptrFromInt(cell);
                if (cell_header.kind != .free) {
                    gc.finalize_cell(rt, cell);
                }
            }
            block = header.next_block;
        }
    }
    for (heap.large_cells.items) |large| {
        gc.finalize_cell(rt, large.address);
    }
}

//
// Returns the size class of a cell of `size` bytes, or null when it is large.
//
pub fn size_class_of(size: u64) ?u32 {
    assert(size > 0);
    if (size <= 128) {
        return @intCast((size + 15) / 16 - 1);
    }
    if (size > largest_small_cell) {
        return null;
    }
    const power: u32 = std.math.log2_int(u64, size - 1);
    const range_start = @as(u64, 1) << @intCast(power);
    const step = range_start / 4;
    const index: u32 = @intCast((size - range_start + step - 1) / step - 1);
    assert(index < 4);
    return 8 + (power - 7) * 4 + index;
}

//
// Returns the cell size of a size class.
//
pub fn cell_size_of(size_class: u32) u64 {
    assert(size_class < size_class_count);
    if (size_class < 8) {
        return (@as(u64, size_class) + 1) * 16;
    }
    const power: u6 = @intCast(7 + (size_class - 8) / 4);
    const range_start = @as(u64, 1) << power;
    return range_start + (@as(u64, (size_class - 8) % 4) + 1) * (range_start / 4);
}

//
// Allocates a zeroed cell of `size` bytes with its header's kind set, collecting first when
// enough has been allocated since the last collection. Returns the cell's address. Running out
// of memory ends the process.
//
pub fn allocate_cell(rt: *Runtime, size: u64, kind: CellKind) u64 {
    assert(size >= 16);
    assert(!rt.heap.collecting);
    rt.heap.bytes_since_collection += size;
    rt.heap.total_allocated_bytes += size;
    if (rt.heap.bytes_since_collection > rt.heap.collection_threshold or __stress_due(rt)) {
        gc.collect_garbage(rt);
    }
    const size_class = size_class_of(size) orelse {
        return __allocate_cell_large(rt, size, kind);
    };
    if (rt.heap.free_lists[size_class] == 0) {
        __allocate_cell_refill(rt, size_class);
    }
    const cell = rt.heap.free_lists[size_class];
    assert(cell != 0);
    const cell_words: [*]u64 = @ptrFromInt(cell);
    rt.heap.free_lists[size_class] = cell_words[1];
    const cell_bytes: [*]u8 = @ptrFromInt(cell);
    @memset(cell_bytes[0..cell_size_of(size_class)], 0);
    const header: *CellHeader = @ptrFromInt(cell);
    header.kind = kind;
    return cell;
}

//
// Whether the stress version of the runtime collects before this allocation: every
// stress_interval-th one, except those collect_garbage itself makes after its sweep.
//
pub inline fn __stress_due(rt: *Runtime) bool {
    if (stress_interval == 0) return false;
    if (rt.heap.stress_paused) return false;
    rt.heap.stress_countdown -= 1;
    if (rt.heap.stress_countdown != 0) return false;
    rt.heap.stress_countdown = stress_interval;
    return true;
}

//
// Maps a large cell by itself and records it in the sorted list of large cells.
//
pub fn __allocate_cell_large(rt: *Runtime, size: u64, kind: CellKind) u64 {
    const length = std.mem.alignForward(u64, size, platform_module.mapping_granularity);
    const memory = platform_module.map_pages(&rt.platform, length) orelse {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
    const address = @intFromPtr(memory);
    const gpa = runtime_state.system_allocator(rt);
    const position = __large_cell_position(rt.heap.large_cells.items, address);
    rt.heap.large_cells.insert(gpa, position, .{
        .address = address,
        .length = length,
    }) catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
    const header: *CellHeader = @ptrFromInt(address);
    header.kind = kind;
    header.large = true;
    return address;
}

//
// Returns the index the large cell at `address` goes at to keep the list sorted.
//
pub fn __large_cell_position(cells: []const LargeCell, address: u64) usize {
    var low: usize = 0;
    var high: usize = cells.len;
    while (low < high) {
        const middle = low + (high - low) / 2;
        if (cells[middle].address < address) {
            low = middle + 1;
        } else {
            high = middle;
        }
    }
    assert(low <= cells.len);
    return low;
}

//
// Gives a size class a fresh block and threads its cells onto the class's free list.
//
pub fn __allocate_cell_refill(rt: *Runtime, size_class: u32) void {
    if (rt.heap.unused_blocks == 0) {
        __allocate_cell_map_chunk(rt);
    }
    const block = rt.heap.unused_blocks;
    assert(block != 0);
    const header: *BlockHeader = @ptrFromInt(block);
    rt.heap.unused_blocks = header.next_block;
    const cell_size = cell_size_of(size_class);
    header.* = .{
        .cell_size = cell_size,
        .cell_count = (block_length - block_header_length) / cell_size,
        .size_class = size_class,
        .next_block = rt.heap.class_blocks[size_class],
    };
    rt.heap.class_blocks[size_class] = block;
    __thread_free_cells(rt, block);
}

//
// Pushes every cell of a block onto its class's free list, marking each free.
//
pub fn __thread_free_cells(rt: *Runtime, block: u64) void {
    const header: *const BlockHeader = @ptrFromInt(block);
    assert(header.cell_count > 0);
    var index: u64 = header.cell_count;
    while (index > 0) {
        index -= 1;
        const cell = block + block_header_length + index * header.cell_size;
        const words: [*]u64 = @ptrFromInt(cell);
        words[0] = 0;
        words[1] = rt.heap.free_lists[header.size_class];
        rt.heap.free_lists[header.size_class] = cell;
    }
}

//
// Maps a chunk, aligned to the block length inside a mapping one block longer, and adds its
// blocks to the unused blocks.
//
pub fn __allocate_cell_map_chunk(rt: *Runtime) void {
    const mapping_length = chunk_length + block_length;
    const memory = platform_module.map_pages(&rt.platform, mapping_length) orelse {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
    const mapping = @intFromPtr(memory);
    const start = std.mem.alignForward(u64, mapping, block_length);
    const gpa = runtime_state.system_allocator(rt);
    var position: usize = 0;
    while (position < rt.heap.chunk_starts.items.len) {
        if (rt.heap.chunk_starts.items[position] > start) {
            break;
        }
        position += 1;
    }
    rt.heap.chunk_starts.insert(gpa, position, start) catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
    rt.heap.chunk_mappings.insert(gpa, position, mapping) catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
    var block = start + chunk_length;
    while (block > start) {
        block -= block_length;
        const header: *BlockHeader = @ptrFromInt(block);
        header.* = .{
            .cell_size = 0,
            .cell_count = 0,
            .size_class = 0,
            .next_block = rt.heap.unused_blocks,
        };
        rt.heap.unused_blocks = block;
    }
}

//
// Returns the address of the live cell that contains `address`, or null when the address is in
// no cell. Conservative scanning calls it on every word that may be a pointer.
//
pub fn cell_containing(heap: *const Heap, address: u64) ?u64 {
    const starts = heap.chunk_starts.items;
    var low: usize = 0;
    var high: usize = starts.len;
    while (low < high) {
        const middle = low + (high - low) / 2;
        if (starts[middle] <= address) {
            low = middle + 1;
        } else {
            high = middle;
        }
    }
    if (low > 0) {
        const chunk_start = starts[low - 1];
        if (address < chunk_start + chunk_length) {
            return __cell_containing_small(address);
        }
    }
    return __cell_containing_large(heap, address);
}

//
// Returns the live cell of a block that contains `address`, inside a chunk.
//
pub fn __cell_containing_small(address: u64) ?u64 {
    const block = address & ~(block_length - 1);
    const header: *const BlockHeader = @ptrFromInt(block);
    if (header.cell_size == 0) {
        return null;
    }
    if (address < block + block_header_length) {
        return null;
    }
    const index = (address - block - block_header_length) / header.cell_size;
    if (index >= header.cell_count) {
        return null;
    }
    const cell = block + block_header_length + index * header.cell_size;
    const cell_header: *const CellHeader = @ptrFromInt(cell);
    if (cell_header.kind == .free) {
        return null;
    }
    return cell;
}

//
// Returns the large cell that contains `address`, or null.
//
pub fn __cell_containing_large(heap: *const Heap, address: u64) ?u64 {
    const cells = heap.large_cells.items;
    const position = __large_cell_position(cells, address + 1);
    if (position == 0) {
        return null;
    }
    const large = cells[position - 1];
    assert(large.address <= address);
    if (address < large.address + large.length) {
        return large.address;
    }
    return null;
}

//
// Returns the size of the cell at `cell`: its size class's cell size or its large mapping.
//
pub fn size_of_cell(heap: *const Heap, cell: u64) u64 {
    const header: *const CellHeader = @ptrFromInt(cell);
    if (header.large) {
        const large = __cell_containing_large(heap, cell) orelse unreachable;
        assert(large == cell);
        const position = __large_cell_position(heap.large_cells.items, cell);
        return heap.large_cells.items[position].length;
    }
    const block = cell & ~(block_length - 1);
    const block_header: *const BlockHeader = @ptrFromInt(block);
    assert(block_header.cell_size != 0);
    return block_header.cell_size;
}

//
// What the heap holds now, as v8.getHeapStatistics and v8.getHeapSpaceStatistics report it.
//
pub const HeapFigures = struct {
    //
    // The bytes of the blocks of every mapped chunk, given to a size class or not.
    //
    small_committed: u64,

    //
    // The bytes of the small cells that are not free: live cells and the garbage the next
    // collection frees, counted at their cell sizes.
    //
    small_used: u64,

    //
    // The bytes of the mappings of every large cell.
    //
    large_committed: u64,
};

//
// Counts what the heap holds now: walks every block given to a size class, adding the cell
// size of each cell that is not free, and adds up the chunks and large cells. A cell the
// collector has not freed yet counts as used, as V8 counts an object until a collection
// frees it.
//
pub fn heap_figures(heap: *const Heap) HeapFigures {
    var figures: HeapFigures = .{
        .small_committed = heap.chunk_starts.items.len * chunk_length,
        .small_used = 0,
        .large_committed = 0,
    };
    for (heap.class_blocks) |first_block| {
        var block = first_block;
        while (block != 0) {
            const header: *const BlockHeader = @ptrFromInt(block);
            var index: u64 = 0;
            while (index < header.cell_count) : (index += 1) {
                const cell = block + block_header_length + index * header.cell_size;
                const cell_header: *const CellHeader = @ptrFromInt(cell);
                if (cell_header.kind != .free) {
                    figures.small_used += header.cell_size;
                }
            }
            block = header.next_block;
        }
    }
    for (heap.large_cells.items) |large| {
        figures.large_committed += large.length;
    }
    assert(figures.small_used <= figures.small_committed);
    return figures;
}

//
// Appends the address of every cell of kind `kind` that is not free, small and large, to
// `out`, in the order of the blocks and then the large cells. Right after a collection every
// such cell is live, which is when v8.queryObjects walks the heap, as V8's QueryObjects does
// after its own collection.
//
pub fn append_cells_of_kind(rt: *Runtime, kind: CellKind, out: *std.ArrayList(u64)) void {
    assert(kind != .free);
    const gpa = runtime_state.system_allocator(rt);
    for (rt.heap.class_blocks) |first_block| {
        var block = first_block;
        while (block != 0) {
            const header: *const BlockHeader = @ptrFromInt(block);
            var index: u64 = 0;
            while (index < header.cell_count) : (index += 1) {
                const cell = block + block_header_length + index * header.cell_size;
                const cell_header: *const CellHeader = @ptrFromInt(cell);
                if (cell_header.kind == kind) {
                    out.append(gpa, cell) catch {
                        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
                    };
                }
            }
            block = header.next_block;
        }
    }
    for (rt.heap.large_cells.items) |large| {
        const cell_header: *const CellHeader = @ptrFromInt(large.address);
        if (cell_header.kind == kind) {
            out.append(gpa, large.address) catch {
                runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
            };
        }
    }
}

//
// Frees every cell the collector left unmarked and clears the marks of the rest: rebuilds every
// free list, returns empty blocks to the unused blocks, unmaps unmarked large cells and calls
// gc.finalize_cell on each freed cell that needs it. Records the live bytes for the next
// threshold.
//
pub fn sweep_heap(rt: *Runtime) void {
    const heap = &rt.heap;
    var live_bytes: u64 = 0;
    heap.free_lists = @splat(0);
    for (0..size_class_count) |size_class| {
        var previous: u64 = 0;
        var block = heap.class_blocks[size_class];
        while (block != 0) {
            const header: *BlockHeader = @ptrFromInt(block);
            const next = header.next_block;
            const live_cells = __sweep_heap_block(rt, block);
            live_bytes += live_cells * header.cell_size;
            if (live_cells == 0) {
                __sweep_heap_release_block(rt, @intCast(size_class), block, previous);
            } else {
                previous = block;
            }
            block = next;
        }
    }
    var index: usize = 0;
    while (index < heap.large_cells.items.len) {
        const large = heap.large_cells.items[index];
        const header: *CellHeader = @ptrFromInt(large.address);
        if (header.marked) {
            header.marked = false;
            live_bytes += large.length;
            index += 1;
            continue;
        }
        gc.finalize_cell(rt, large.address);
        _ = heap.large_cells.orderedRemove(index);
        platform_module.unmap_pages(&rt.platform, @ptrFromInt(large.address), large.length);
    }
    heap.live_bytes = live_bytes;
    heap.bytes_since_collection = 0;
    heap.collection_threshold = @max(minimum_collection_threshold, live_bytes);
}

//
// Sweeps one block: frees its unmarked cells onto the free list, clears the marks of the rest.
// Returns how many cells are live.
//
pub fn __sweep_heap_block(rt: *Runtime, block: u64) u64 {
    const header: *const BlockHeader = @ptrFromInt(block);
    var live_cells: u64 = 0;
    var index: u64 = header.cell_count;
    while (index > 0) {
        index -= 1;
        const cell = block + block_header_length + index * header.cell_size;
        const cell_header: *CellHeader = @ptrFromInt(cell);
        if (cell_header.kind != .free) {
            if (cell_header.marked) {
                cell_header.marked = false;
                live_cells += 1;
                continue;
            }
            gc.finalize_cell(rt, cell);
            if (stress_interval != 0) {
                const bytes: [*]u8 = @ptrFromInt(cell);
                @memset(bytes[16..header.cell_size], stress_spoil_byte);
            }
        }
        const words: [*]u64 = @ptrFromInt(cell);
        words[0] = 0;
        words[1] = rt.heap.free_lists[header.size_class];
        rt.heap.free_lists[header.size_class] = cell;
    }
    assert(live_cells <= header.cell_count);
    return live_cells;
}

//
// Takes a block with no live cells out of its class, unlinking its cells from the free list the
// sweep just built, and puts it on the unused blocks for any class to take.
//
pub fn __sweep_heap_release_block(rt: *Runtime, size_class: u32, block: u64, previous: u64) void {
    const header: *BlockHeader = @ptrFromInt(block);
    assert(header.size_class == size_class);
    if (previous == 0) {
        rt.heap.class_blocks[size_class] = header.next_block;
    } else {
        const previous_header: *BlockHeader = @ptrFromInt(previous);
        previous_header.next_block = header.next_block;
    }
    // The block's cells were pushed last, so they are the first cell_count entries of the list.
    var count = header.cell_count;
    while (count > 0) {
        const cell = rt.heap.free_lists[size_class];
        assert(cell & ~(block_length - 1) == block);
        const words: [*]const u64 = @ptrFromInt(cell);
        rt.heap.free_lists[size_class] = words[1];
        count -= 1;
    }
    header.* = .{
        .cell_size = 0,
        .cell_count = 0,
        .size_class = 0,
        .next_block = rt.heap.unused_blocks,
    };
    rt.heap.unused_blocks = block;
}

test {
    _ = @import("heap.test.zig");
}
