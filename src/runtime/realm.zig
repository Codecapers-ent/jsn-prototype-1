//
// Creates and destroys a Runtime: maps its state, sets up system memory, the heap, the intern
// table, the common names and well-known symbols, and the realm's built-ins.
//

const std = @import("std");
const builtin = @import("builtin");
const coroutine = @import("coroutine.zig");
const descriptor_reads = @import("descriptor-reads.zig");
const heap = @import("heap.zig");
const intern = @import("intern.zig");
const module_records = @import("module-records.zig");
const platform_module = @import("platform.zig");
const registry = @import("builtins/registry.zig");
const runtime_state = @import("runtime-state.zig");
const string = @import("string.zig");
const symbol = @import("symbol.zig");
const system_memory = @import("system-memory.zig");
const value_module = @import("value.zig");

const assert = std.debug.assert;
const Platform = platform_module.Platform;
const Runtime = runtime_state.Runtime;

//
// The descriptions of the well-known symbols, in WellKnownSymbol order.
//
pub const well_known_descriptions = [_][]const u8{
    "Symbol.asyncIterator",
    "Symbol.hasInstance",
    "Symbol.isConcatSpreadable",
    "Symbol.iterator",
    "Symbol.match",
    "Symbol.matchAll",
    "Symbol.replace",
    "Symbol.search",
    "Symbol.species",
    "Symbol.split",
    "Symbol.toPrimitive",
    "Symbol.toStringTag",
    "Symbol.unscopables",
    "Symbol.dispose",
    "Symbol.asyncDispose",
};

comptime {
    assert(well_known_descriptions.len == runtime_state.well_known_symbol_count);
}

//
// Returns the length of the mapping that holds a Runtime.
//
pub fn runtime_mapping_length() u64 {
    return std.mem.alignForward(u64, @sizeOf(Runtime), platform_module.mapping_granularity);
}

//
// Makes a Runtime with its realm. `stack_base` is the highest native stack address the
// collector scans. Stops the program when memory runs out.
//
pub fn create_runtime(platform: *const Platform, stack_base: u64) *Runtime {
    const memory = platform_module.map_pages(platform, runtime_mapping_length()) orelse {
        _ = platform_module.write_bytes(platform, .standard_error, "Fatal: the runtime ran out of memory.\n");
        platform_module.exit_process(platform, 1);
    };
    const rt: *Runtime = @ptrCast(@alignCast(memory));
    rt.* = .{
        .platform = platform.*,
        .system_memory = undefined,
        .heap = undefined,
        .pending_exception = value_module.undefined_value,
        .pending_is_return = 0,
        .stack_base = stack_base,
        .current_coroutine = 0,
        .free_coroutine_stacks = 0,
        .intrinsics = @splat(value_module.undefined_value),
        .symbols = @splat(value_module.undefined_value),
        .names = @splat(value_module.undefined_value),
        .intern_table = &.{},
        .intern_count = 0,
        .intern_removed_count = 0,
        .symbol_registry = .empty,
        .jobs = .empty,
        .job_queue_head = 0,
        .timer_slots = .empty,
        .timer_lists = .empty,
        .timer_queue = .empty,
        .next_timer_id = 1,
        .next_timer_list_id = 1,
        .referenced_timer_count = 0,
        .immediates = .empty,
        .immediate_head = 0,
        .loop_milliseconds = 0,
        .loop_start_nanoseconds = 0,
        .console_indentation = 0,
        .console_counts = value_module.undefined_value,
        .join_stack = .empty,
        .rooted_values = .empty,
        .unhandled_rejections = .empty,
        .program = null,
        .module_records = 0,
        .random_state = .{ 0, 0 },
        .symbol_hash_seed = 0x9E3779B97F4A7C15,
        .native_depth = 0,
        .inspect_depth = 0,
        .inspect_function = value_module.undefined_value,
        .node_is_node_error = value_module.undefined_value,
        .node_errors_state = value_module.undefined_value,
        .tick_hook = value_module.undefined_value,
        .before_exit_hook = value_module.undefined_value,
        .exit_hook = value_module.undefined_value,
        .write_failed_hook = value_module.undefined_value,
    };
    rt.loop_start_nanoseconds = platform_module.monotonic_nanoseconds(&rt.platform);
    system_memory.init_system_memory(&rt.system_memory, &rt.platform);
    if (builtin.is_test) {
        // The unit tests check the runtime's memory for leaks as they check their own.
        system_memory.check_with_debug_allocator(&rt.system_memory, std.testing.allocator);
    }
    heap.init_heap(&rt.heap);
    __create_runtime_seed(rt);
    for (&rt.names, 0..) |*name, position| {
        name.* = intern.intern_latin1(rt, runtime_state.name_text(@enumFromInt(position)));
    }
    for (&rt.symbols, well_known_descriptions) |*slot, description| {
        slot.* = symbol.create_symbol(rt, string.string_from_latin1(rt, description));
    }
    registry.install_builtins(rt);
    // The realm is ready: the moment performance.nodeTiming reports as `environment`.
    rt.milestones.environment = platform_module.monotonic_nanoseconds(&rt.platform);
    return rt;
}

//
// Seeds Math.random's state from the platform's random source.
//
pub fn __create_runtime_seed(rt: *Runtime) void {
    var bytes: [16]u8 = @splat(0);
    platform_module.fill_random(&rt.platform, &bytes);
    rt.random_state[0] = std.mem.readInt(u64, bytes[0..8], .little) | 1;
    rt.random_state[1] = std.mem.readInt(u64, bytes[8..16], .little);
}

//
// Frees everything a Runtime holds and unmaps it (tests make and destroy many). Returns the
// system memory blocks still live, which is 0 when nothing leaked.
//
pub fn destroy_runtime(rt: *Runtime) u64 {
    const gpa = runtime_state.system_allocator(rt);
    module_records.deinit_module_records(rt);
    rt.symbol_registry.deinit(gpa);
    rt.jobs.deinit(gpa);
    rt.timer_slots.deinit(gpa);
    rt.timer_lists.deinit(gpa);
    rt.timer_queue.deinit(gpa);
    rt.immediates.deinit(gpa);
    rt.join_stack.deinit(gpa);
    rt.rooted_values.deinit(gpa);
    rt.unhandled_rejections.deinit(gpa);
    rt.kept_objects.deinit(gpa);
    descriptor_reads.deinit(rt);
    heap.deinit_heap(rt);
    intern.deinit_intern_table(rt);
    coroutine.release_pooled_stacks(rt);
    const leaked = system_memory.deinit_system_memory(&rt.system_memory);
    const platform = rt.platform;
    platform_module.unmap_pages(&platform, @ptrCast(rt), runtime_mapping_length());
    return leaked;
}

test {
    _ = @import("realm.test.zig");
}
