//
// Collects garbage: stops the program, marks every cell reachable from the roots and lets
// heap.sweep_heap free the rest. The roots are the Runtime's own words and tables, the program's
// global cells, and the native stacks scanned conservatively: every word that is a NaN-boxed
// pointer or a raw pointer into a cell marks that cell. Inside cells tracing knows each kind's
// words: a string rope's halves, an object's prototype, properties, elements and class words, a
// table's keys and values, an environment's parent and slots.
//

const std = @import("std");
const builtin = @import("builtin");
const collection_table = @import("collection-table.zig");
const collections = @import("builtins/collections.zig");
const coroutine = @import("coroutine.zig");
const heap_module = @import("heap.zig");
const object_module = @import("object.zig");
const promise = @import("promise.zig");
const value_array = @import("value-array.zig");
const intern = @import("intern.zig");
const module_records = @import("module-records.zig");
const object_layout = @import("object-layout.zig");
const program_info = @import("program-info.zig");
const runtime_state = @import("runtime-state.zig");
const value_module = @import("value.zig");

const assert = std.debug.assert;
const CellHeader = heap_module.CellHeader;
const Runtime = runtime_state.Runtime;
const Value = value_module.Value;

//
// The work list of a collection: cells marked whose words are not traced yet.
//
pub const MarkStack = std.ArrayList(u64);

//
// Runs a whole collection. Allocation calls it when the threshold is reached.
//
pub fn collect_garbage(rt: *Runtime) void {
    assert(!rt.heap.collecting);
    if (rt.gc_hook) |hook| {
        hook(rt, true);
    }
    rt.heap.collecting = true;
    var mark_stack: MarkStack = .empty;
    const gpa = runtime_state.system_allocator(rt);
    weak_containers.clearRetainingCapacity();
    mark_roots(rt, &mark_stack);
    scan_native_stacks(rt, &mark_stack);
    drain_mark_stack(rt, &mark_stack);
    mark_ephemerons(rt, &mark_stack);
    mark_stack.deinit(gpa);
    const first_cleanup_job = rt.jobs.items.len;
    clear_weak_containers(rt);
    const end_cleanup_job = rt.jobs.items.len;
    intern.remove_unmarked_strings(rt);
    heap_module.sweep_heap(rt);
    rt.heap.collection_count += 1;
    rt.heap.collecting = false;
    // The stress version of the runtime would collect again inside these, at their allocations.
    const was_paused = rt.heap.stress_paused;
    rt.heap.stress_paused = true;
    bind_cleanup_jobs(rt, first_cleanup_job, end_cleanup_job);
    if (rt.gc_hook) |hook| {
        hook(rt, false);
    }
    rt.heap.stress_paused = was_paused;
}

//
// The live weak containers (WeakMap, WeakSet, WeakRef, FinalizationRegistry cells) the current
// collection traced, in the order it traced them. Tracing records them; after marking their
// dead entries are removed before the sweep and the list is freed.
//
pub threadlocal var weak_containers: std.ArrayList(u64) = .empty;

//
// Traces a weak container's strong words and records it: a WeakMap's or WeakSet's entry array
// and index are marked without tracing their keys and values, a WeakRef's target is left
// unmarked, a FinalizationRegistry's cleanup callback and held values are marked but not its
// targets and unregister tokens. Called by object_layout.trace_object for those classes.
//
pub fn trace_weak_object(rt: *Runtime, mark_stack: *MarkStack, cell: u64) void {
    weak_containers.append(runtime_state.system_allocator(rt), cell) catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
    const object: *const object_layout.Object = @ptrFromInt(cell);
    const class: object_layout.ObjectClass = @enumFromInt(object.header.class);
    switch (class) {
        .weak_map, .weak_set => {
            const table: *const collection_table.TableObject = @ptrFromInt(cell);
            mark_without_tracing(table.collection.entries);
            if (table.collection.index != 0) {
                mark_cell(rt, mark_stack, table.collection.index);
            }
        },
        .finalization_registry => {
            const registry: *const collections.RegistryObject = @ptrFromInt(cell);
            mark_word(rt, mark_stack, registry.cleanup);
            mark_without_tracing(registry.cells);
            if (registry.cells != 0) {
                const triples = value_array.values_of(registry.cells);
                var position: u64 = 0;
                while (position < registry.count) : (position += 1) {
                    mark_word(rt, mark_stack, triples[position * 3 + 1]);
                }
            }
        },
        else => {
            assert(class == .weak_ref);
        },
    }
}

//
// Sets the mark of a cell (a weak container's entry array) without queuing it, so its words
// are not traced. Does nothing for 0.
//
pub fn mark_without_tracing(cell: u64) void {
    if (cell == 0) {
        return;
    }
    const header: *CellHeader = @ptrFromInt(cell);
    header.marked = true;
}

//
// Returns whether a value survives this collection: a value that is no heap cell always does,
// a cell when it is marked.
//
pub fn is_live(rt: *Runtime, word: u64) bool {
    if (!value_module.is_heap_value(word)) {
        return true;
    }
    const cell = heap_module.cell_containing(&rt.heap, word & value_module.payload_mask) orelse {
        return true;
    };
    const header: *const CellHeader = @ptrFromInt(cell);
    return header.marked;
}

//
// Ephemeron marking: a WeakMap value is marked only once its key is marked. Repeats over the
// recorded maps until a pass marks nothing new, since a marked value can make other keys live
// (and record more weak maps).
//
pub fn mark_ephemerons(rt: *Runtime, mark_stack: *MarkStack) void {
    var changed = true;
    while (changed) {
        changed = false;
        var index: usize = 0;
        while (index < weak_containers.items.len) : (index += 1) {
            const cell = weak_containers.items[index];
            const object: *const object_layout.Object = @ptrFromInt(cell);
            const class: object_layout.ObjectClass = @enumFromInt(object.header.class);
            if (class != .weak_map and class != .weak_set) {
                continue;
            }
            const table: *const collection_table.TableObject = @ptrFromInt(cell);
            const pairs = collection_table.pairs_of(table);
            var position: usize = 0;
            while (position < pairs.len) : (position += 2) {
                const key = pairs[position];
                if (key == value_module.empty_value or !is_live(rt, key)) {
                    continue;
                }
                mark_word(rt, mark_stack, pairs[position + 1]);
            }
            if (mark_stack.items.len > 0) {
                drain_mark_stack(rt, mark_stack);
                changed = true;
            }
        }
    }
}

//
// Removes what this collection is about to free from the live weak containers: WeakMap and
// WeakSet entries whose key died, WeakRef targets that died (deref then returns undefined),
// and FinalizationRegistry cells whose target died, queuing a cleanup job with the held value
// for each. Dead unregister tokens no longer match anything.
//
pub fn clear_weak_containers(rt: *Runtime) void {
    for (weak_containers.items) |cell| {
        const object: *const object_layout.Object = @ptrFromInt(cell);
        const class: object_layout.ObjectClass = @enumFromInt(object.header.class);
        switch (class) {
            .weak_map, .weak_set => {
                const table: *collection_table.TableObject = @ptrFromInt(cell);
                const pairs = collection_table.pairs_of(table);
                var position: usize = 0;
                while (position < pairs.len) : (position += 2) {
                    const key = pairs[position];
                    if (key == value_module.empty_value or is_live(rt, key)) {
                        continue;
                    }
                    pairs[position] = value_module.empty_value;
                    pairs[position + 1] = value_module.undefined_value;
                    table.collection.size -= 1;
                }
            },
            .weak_ref => {
                const weak_ref: *collections.WeakRefObject = @ptrFromInt(cell);
                if (!is_live(rt, weak_ref.target)) {
                    weak_ref.target = value_module.undefined_value;
                }
            },
            else => {
                clear_registry(rt, @ptrFromInt(cell));
            },
        }
    }
    weak_containers.deinit(runtime_state.system_allocator(rt));
    weak_containers = .empty;
}

//
// Drops a FinalizationRegistry's cells whose target died, queuing for each a job that holds the
// cleanup callback and the held value (bind_cleanup_jobs turns it into a call after the sweep).
//
pub fn clear_registry(rt: *Runtime, registry: *collections.RegistryObject) void {
    if (registry.cells == 0) {
        return;
    }
    const triples = value_array.values_of(registry.cells);
    var kept: u64 = 0;
    var position: u64 = 0;
    while (position < registry.count) : (position += 1) {
        const triple = triples[position * 3 ..][0..3];
        if (!is_live(rt, triple[0])) {
            promise.enqueue_job(rt, .{
                .kind = runtime_state.job_kind.callback,
                .first = registry.cleanup,
                .second = value_module.undefined_value,
                .third = triple[1],
            });
            continue;
        }
        var token = triple[2];
        if (!is_live(rt, token)) {
            token = value_module.empty_value;
        }
        triples[kept * 3] = triple[0];
        triples[kept * 3 + 1] = triple[1];
        triples[kept * 3 + 2] = token;
        kept += 1;
    }
    @memset(triples[kept * 3 .. registry.count * 3], value_module.undefined_value);
    registry.count = kept;
}

//
// Turns the cleanup jobs queued by this collection into calls of cleanup(heldValue): each job's
// function becomes a bound function of the callback with the held value. Runs after the sweep,
// when allocation is allowed again; the queued jobs keep the callbacks and held values alive.
//
pub fn bind_cleanup_jobs(rt: *Runtime, first: usize, end: usize) void {
    var index = first;
    while (index < end) : (index += 1) {
        const job = rt.jobs.items[index];
        const bound = bound_cleanup_call(rt, job.first, job.third);
        rt.jobs.items[index].first = bound;
        rt.jobs.items[index].third = value_module.undefined_value;
    }
}

//
// Marks the cells the Runtime holds: every word of the Runtime itself, its queues and tables,
// the slices of values native code has rooted with runtime_state.root_values, and the program's
// global cells.
//
pub fn mark_roots(rt: *Runtime, mark_stack: *MarkStack) void {
    const runtime_words: [*]const u64 = @ptrCast(rt);
    scan_words(rt, mark_stack, runtime_words[0 .. @sizeOf(Runtime) / 8]);
    scan_words(rt, mark_stack, rt.symbol_registry.items);
    const job_words: [*]const u64 = @ptrCast(rt.jobs.items.ptr);
    const job_word_count = rt.jobs.items.len * (@sizeOf(runtime_state.Job) / 8);
    scan_words(rt, mark_stack, job_words[0..job_word_count]);
    const timer_words: [*]const u64 = @ptrCast(rt.timer_slots.items.ptr);
    const timer_word_count = rt.timer_slots.items.len * (@sizeOf(runtime_state.Timer) / 8);
    scan_words(rt, mark_stack, timer_words[0..timer_word_count]);
    const immediate_words: [*]const u64 = @ptrCast(rt.immediates.items.ptr);
    const immediate_word_count = rt.immediates.items.len * (@sizeOf(runtime_state.Immediate) / 8);
    scan_words(rt, mark_stack, immediate_words[0..immediate_word_count]);
    scan_words(rt, mark_stack, rt.unhandled_rejections.items);
    scan_words(rt, mark_stack, rt.kept_objects.items);
    for (rt.descriptor_reads.items) |read| {
        scan_words(rt, mark_stack, &.{ read.held, read.frame.context, read.frame.resource });
    }
    for (rt.rooted_values.items) |values| {
        scan_words(rt, mark_stack, values.*);
    }
    if (rt.program) |program| {
        scan_words(rt, mark_stack, program_info.globals_of(program));
    }
    module_records.mark_module_records(rt, mark_stack);
}

//
// Scans the stack the program runs on now, from the current stack pointer to its top, after
// saving every general-purpose register into a buffer on that stack, then the stacks of the
// coroutines that resumed it.
//
pub fn scan_native_stacks(rt: *Runtime, mark_stack: *MarkStack) void {
    var registers: [32]u64 = @splat(0);
    spill_registers(&registers);
    const low = @intFromPtr(&registers);
    var top = rt.stack_base;
    if (rt.current_coroutine != 0) {
        top = coroutine.stack_top_of(rt.current_coroutine);
    }
    assert(low < top);
    scan_range(rt, mark_stack, low, top);
    coroutine.scan_resumer_stacks(rt, mark_stack);
}

//
// Stores every general-purpose register into `registers`, so pointers held only in registers
// are seen by the stack scan.
//
pub noinline fn spill_registers(registers: *[32]u64) void {
    switch (builtin.cpu.arch) {
        .x86_64 => {
            asm volatile (
                \\ movq %%rax, 0(%[buffer])
                \\ movq %%rbx, 8(%[buffer])
                \\ movq %%rcx, 16(%[buffer])
                \\ movq %%rdx, 24(%[buffer])
                \\ movq %%rsi, 32(%[buffer])
                \\ movq %%rdi, 40(%[buffer])
                \\ movq %%rbp, 48(%[buffer])
                \\ movq %%r8, 56(%[buffer])
                \\ movq %%r9, 64(%[buffer])
                \\ movq %%r10, 72(%[buffer])
                \\ movq %%r11, 80(%[buffer])
                \\ movq %%r12, 88(%[buffer])
                \\ movq %%r13, 96(%[buffer])
                \\ movq %%r14, 104(%[buffer])
                \\ movq %%r15, 112(%[buffer])
                :
                : [buffer] "r" (registers),
                : .{ .memory = true });
        },
        .aarch64 => {
            asm volatile (
                \\ stp x0, x1, [%[buffer], #0]
                \\ stp x2, x3, [%[buffer], #16]
                \\ stp x4, x5, [%[buffer], #32]
                \\ stp x6, x7, [%[buffer], #48]
                \\ stp x8, x9, [%[buffer], #64]
                \\ stp x10, x11, [%[buffer], #80]
                \\ stp x12, x13, [%[buffer], #96]
                \\ stp x14, x15, [%[buffer], #112]
                \\ stp x16, x17, [%[buffer], #128]
                \\ stp x19, x20, [%[buffer], #144]
                \\ stp x21, x22, [%[buffer], #160]
                \\ stp x23, x24, [%[buffer], #176]
                \\ stp x25, x26, [%[buffer], #192]
                \\ stp x27, x28, [%[buffer], #208]
                \\ stp x29, x30, [%[buffer], #224]
                :
                : [buffer] "r" (registers),
                : .{ .memory = true });
        },
        else => {
            @compileError("The runtime runs on x86_64 and aarch64.");
        },
    }
}

//
// Scans the words from `low` up to `high`, both 8-byte aligned addresses of a stack.
//
pub fn scan_range(rt: *Runtime, mark_stack: *MarkStack, low: u64, high: u64) void {
    assert(low <= high);
    const start = std.mem.alignForward(u64, low, 8);
    const end = std.mem.alignBackward(u64, high, 8);
    if (start >= end) {
        return;
    }
    const words: [*]const u64 = @ptrFromInt(start);
    scan_words(rt, mark_stack, words[0 .. (end - start) / 8]);
}

//
// Marks the cell each word may point to: a NaN-boxed pointer value's payload or a raw pointer
// into a cell.
//
pub fn scan_words(rt: *Runtime, mark_stack: *MarkStack, words: []const u64) void {
    for (words) |word| {
        mark_word(rt, mark_stack, word);
    }
}

//
// Marks the cell one word may point to.
//
pub fn mark_word(rt: *Runtime, mark_stack: *MarkStack, word: u64) void {
    var address = word;
    if (value_module.is_heap_value(word)) {
        address = word & value_module.payload_mask;
    } else {
        if (word > value_module.payload_mask) {
            return;
        }
        if (word < 4096) {
            return;
        }
    }
    const cell = heap_module.cell_containing(&rt.heap, address) orelse {
        return;
    };
    mark_cell(rt, mark_stack, cell);
}

//
// Marks a cell and queues it for tracing, unless it is marked already.
//
pub fn mark_cell(rt: *Runtime, mark_stack: *MarkStack, cell: u64) void {
    const header: *CellHeader = @ptrFromInt(cell);
    assert(header.kind != .free);
    if (header.marked) {
        return;
    }
    header.marked = true;
    mark_stack.append(runtime_state.system_allocator(rt), cell) catch {
        runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
    };
}

//
// Traces queued cells until none is left.
//
pub fn drain_mark_stack(rt: *Runtime, mark_stack: *MarkStack) void {
    while (mark_stack.pop()) |cell| {
        trace_cell(rt, mark_stack, cell);
    }
    assert(mark_stack.items.len == 0);
}

//
// Marks every cell a cell's words point to, by its kind.
//
pub fn trace_cell(rt: *Runtime, mark_stack: *MarkStack, cell: u64) void {
    const header: *const CellHeader = @ptrFromInt(cell);
    const words: [*]const u64 = @ptrFromInt(cell);
    switch (header.kind) {
        .free => {
            unreachable;
        },
        .string, .bigint, .byte_array => {},
        .rope => {
            scan_words(rt, mark_stack, words[2..4]);
        },
        .symbol => {
            scan_words(rt, mark_stack, words[1..2]);
        },
        .object => {
            object_layout.trace_object(rt, mark_stack, cell);
        },
        .property_table => {
            scan_words(rt, mark_stack, words[0..object_layout.property_table_word_count(cell)][3..]);
        },
        .value_array => {
            // Only its owner knows which values of a weak container's array live.
            if (header.kind_bits & value_array.kind_bit_weak != 0) {
                return;
            }
            scan_words(rt, mark_stack, words[0 .. 2 + object_layout.value_array_capacity(cell)][2..]);
        },
        .environment => {
            scan_words(rt, mark_stack, words[0 .. 2 + header.flags][1..]);
        },
    }
}

//
// Runs the clean-up a cell needs before its memory is reused: a suspended generator's coroutine
// stack goes back to the pool. Called by the sweep for each cell it frees.
//
pub fn finalize_cell(rt: *Runtime, cell: u64) void {
    const header: *const CellHeader = @ptrFromInt(cell);
    if (header.kind != .object) {
        return;
    }
    object_layout.finalize_object(rt, cell);
}

//
// An internal bound function that calls `cleanup` with `held` (never seen by the program, so its
// prototype is null and reading the callback's prototype cannot run a proxy trap).
//
pub fn bound_cleanup_call(rt: *Runtime, cleanup: Value, held: Value) Value {
    const made = object_module.allocate_object(rt, object_layout.BoundFunctionObject, .bound_function, value_module.null_value);
    made.object.header.flags |= object_layout.object_flag.callable;
    made.target = cleanup;
    made.bound_this = value_module.undefined_value;
    made.bound_argument_count = 1;
    made.bound_arguments = value_array.value_array_from(rt, &.{held});
    return object_layout.value_of_object(&made.object);
}

test {
    _ = @import("gc.test.zig");
}
