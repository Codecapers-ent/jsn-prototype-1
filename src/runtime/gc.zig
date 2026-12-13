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
const coroutine = @import("coroutine.zig");
const heap_module = @import("heap.zig");
const intern = @import("intern.zig");
const module_records = @import("module-records.zig");
const object_layout = @import("object-layout.zig");
const program_info = @import("program-info.zig");
const runtime_state = @import("runtime-state.zig");
const value_module = @import("value.zig");

const assert = std.debug.assert;
const CellHeader = heap_module.CellHeader;
const Runtime = runtime_state.Runtime;

//
// The work list of a collection: cells marked whose words are not traced yet.
//
pub const MarkStack = std.ArrayList(u64);

//
// Runs a whole collection. Allocation calls it when the threshold is reached.
//
pub fn collect_garbage(rt: *Runtime) void {
    assert(!rt.heap.collecting);
    rt.heap.collecting = true;
    var mark_stack: MarkStack = .empty;
    const gpa = runtime_state.system_allocator(rt);
    mark_roots(rt, &mark_stack);
    scan_native_stacks(rt, &mark_stack);
    drain_mark_stack(rt, &mark_stack);
    mark_stack.deinit(gpa);
    intern.remove_unmarked_strings(rt);
    heap_module.sweep_heap(rt);
    rt.heap.collection_count += 1;
    rt.heap.collecting = false;
}

//
// Marks the cells the Runtime holds: every word of the Runtime itself, its queues and tables,
// and the program's global cells.
//
pub fn mark_roots(rt: *Runtime, mark_stack: *MarkStack) void {
    const runtime_words: [*]const u64 = @ptrCast(rt);
    scan_words(rt, mark_stack, runtime_words[0 .. @sizeOf(Runtime) / 8]);
    scan_words(rt, mark_stack, rt.symbol_registry.items);
    const job_words: [*]const u64 = @ptrCast(rt.jobs.items.ptr);
    scan_words(rt, mark_stack, job_words[0 .. rt.jobs.items.len * 4]);
    const timer_words: [*]const u64 = @ptrCast(rt.timer_slots.items.ptr);
    const timer_word_count = rt.timer_slots.items.len * (@sizeOf(runtime_state.Timer) / 8);
    scan_words(rt, mark_stack, timer_words[0..timer_word_count]);
    const immediate_words: [*]const u64 = @ptrCast(rt.immediates.items.ptr);
    const immediate_word_count = rt.immediates.items.len * (@sizeOf(runtime_state.Immediate) / 8);
    scan_words(rt, mark_stack, immediate_words[0..immediate_word_count]);
    scan_words(rt, mark_stack, rt.unhandled_rejections.items);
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

test {
    _ = @import("gc.test.zig");
}
