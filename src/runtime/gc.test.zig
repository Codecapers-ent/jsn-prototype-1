//
// Tests gc.zig.
//

const std = @import("std");
const gc = @import("gc.zig");
const heap_module = @import("heap.zig");
const intern = @import("intern.zig");
const promise = @import("promise.zig");
const runtime_state = @import("runtime-state.zig");
const string = @import("string.zig");
const symbol = @import("symbol.zig");
const test_runtime = @import("test-runtime.zig");
const value_module = @import("value.zig");

const testing = std.testing;

const CellHeader = heap_module.CellHeader;
const Runtime = runtime_state.Runtime;
const Value = value_module.Value;

//
// Returns the cell a heap value points to.
//
fn cell_of(rt: *Runtime, value: Value) u64 {
    return heap_module.cell_containing(&rt.heap, value & value_module.payload_mask).?;
}

//
// Finishes a collection that a test started by marking cells itself: marks the real roots too,
// then sweeps, so the marks the test set are cleared and nothing live is freed.
//
fn finish_collection(rt: *Runtime, mark_stack: *gc.MarkStack) void {
    gc.mark_roots(rt, mark_stack);
    gc.scan_native_stacks(rt, mark_stack);
    gc.drain_mark_stack(rt, mark_stack);
    mark_stack.deinit(runtime_state.system_allocator(rt));
    intern.remove_unmarked_strings(rt);
    heap_module.sweep_heap(rt);
}

test "collect_garbage counts collections and frees cells nothing reaches" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    gc.collect_garbage(rt);
    const count = rt.heap.collection_count;
    const live_before = rt.heap.live_bytes;
    var index: u32 = 0;
    while (index < 2000) : (index += 1) {
        var buffer: [64]u8 = undefined;
        const bytes = std.fmt.bufPrint(&buffer, "garbage string number {d} padded out", .{index});
        _ = test_runtime.text(rt, bytes catch unreachable);
    }
    gc.collect_garbage(rt);
    try testing.expectEqual(count + 1, rt.heap.collection_count);
    try testing.expect(!rt.heap.collecting);
    try testing.expect(rt.heap.live_bytes < live_before + 2000 * 32);
}

test "collect_garbage keeps a string a stack slot holds" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    // TestRuntime.init records its own frame as the stack base, which lies below this test's
    // frame, so the scan would miss this test's locals without moving the base up.
    rt.stack_base = test_runtime.stack_base_of_test();
    var kept: Value = test_runtime.text(rt, "a string kept alive by the native stack");
    const slot: *volatile Value = &kept;
    gc.collect_garbage(rt);
    gc.collect_garbage(rt);
    const outcome: test_runtime.Outcome = .{ .value = slot.* };
    try test_runtime.expect_text(rt, outcome, "a string kept alive by the native stack");
}

test "mark_roots marks the values of a rooted slice in system memory, and not once it is unrooted" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const gpa = runtime_state.system_allocator(rt);
    var list: std.ArrayList(Value) = .empty;
    defer list.deinit(gpa);
    runtime_state.root_values(rt, &list.items);
    // The slice is read through the list's own field, so a value appended after rooting counts.
    try list.append(gpa, test_runtime.text(rt, "a string only a rooted list holds"));
    try testing.expectEqual(@as(usize, 1), rt.rooted_values.items.len);
    var mark_stack: gc.MarkStack = .empty;
    gc.mark_roots(rt, &mark_stack);
    try testing.expect(gc.is_live(rt, list.items[0]));
    finish_collection(rt, &mark_stack);
    try test_runtime.expect_text(rt, .{ .value = list.items[0] }, "a string only a rooted list holds");
    runtime_state.unroot_values(rt, &list.items);
    try testing.expectEqual(@as(usize, 0), rt.rooted_values.items.len);
    mark_stack = .empty;
    gc.mark_roots(rt, &mark_stack);
    try testing.expect(!gc.is_live(rt, list.items[0]));
    finish_collection(rt, &mark_stack);
}

test "unroot_values removes the slice it is given whatever order slices were rooted in" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    var first: std.ArrayList(Value) = .empty;
    var second: std.ArrayList(Value) = .empty;
    runtime_state.root_values(rt, &first.items);
    runtime_state.root_values(rt, &second.items);
    runtime_state.unroot_values(rt, &first.items);
    try testing.expectEqual(@as(usize, 1), rt.rooted_values.items.len);
    try testing.expect(rt.rooted_values.items[0] == &second.items);
    runtime_state.unroot_values(rt, &second.items);
    try testing.expectEqual(@as(usize, 0), rt.rooted_values.items.len);
}

test "mark_word skips words that are not cell addresses" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    var mark_stack: gc.MarkStack = .empty;
    gc.mark_word(rt, &mark_stack, 0);
    gc.mark_word(rt, &mark_stack, 4095);
    gc.mark_word(rt, &mark_stack, value_module.from_number(1.5));
    gc.mark_word(rt, &mark_stack, value_module.payload_mask);
    var local: u64 = 0;
    gc.mark_word(rt, &mark_stack, @intFromPtr(&local));
    try testing.expectEqual(@as(usize, 0), mark_stack.items.len);
    finish_collection(rt, &mark_stack);
}

test "mark_word marks a cell once, by value or by raw address" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const value = test_runtime.text(rt, "a string marked by hand in this test");
    const cell = cell_of(rt, value);
    var mark_stack: gc.MarkStack = .empty;
    gc.mark_word(rt, &mark_stack, value);
    gc.mark_word(rt, &mark_stack, cell);
    gc.mark_word(rt, &mark_stack, cell + 8);
    try testing.expectEqual(@as(usize, 1), mark_stack.items.len);
    try testing.expectEqual(cell, mark_stack.items[0]);
    const header: *const CellHeader = @ptrFromInt(cell);
    try testing.expect(header.marked);
    finish_collection(rt, &mark_stack);
    try testing.expect(!header.marked);
}

test "scan_range reads only whole aligned words inside the range" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const value = test_runtime.text(rt, "a string found by scan_range in a buffer");
    var words: [3]u64 = .{ 0, value, 0 };
    const start = @intFromPtr(&words);
    var mark_stack: gc.MarkStack = .empty;
    gc.scan_range(rt, &mark_stack, start + 8, start + 8);
    gc.scan_range(rt, &mark_stack, start + 9, start + 15);
    try testing.expectEqual(@as(usize, 0), mark_stack.items.len);
    gc.scan_range(rt, &mark_stack, start + 1, start + 24);
    try testing.expectEqual(@as(usize, 1), mark_stack.items.len);
    finish_collection(rt, &mark_stack);
}

test "drain_mark_stack traces ropes, symbols and objects" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const left = test_runtime.text(rt, "the left half of a rope that is long enough");
    const right = test_runtime.text(rt, "the right half of a rope that is long enough");
    const rope = try string.concat(rt, left, right);
    const description = test_runtime.text(rt, "a symbol description traced from the cell");
    const sym = symbol.create_symbol(rt, description);
    const object_value = test_runtime.lookup(rt, "Object.prototype");
    var mark_stack: gc.MarkStack = .empty;
    gc.mark_word(rt, &mark_stack, rope);
    gc.mark_word(rt, &mark_stack, sym);
    gc.mark_word(rt, &mark_stack, object_value);
    gc.drain_mark_stack(rt, &mark_stack);
    const description_header: *const CellHeader = @ptrFromInt(cell_of(rt, description));
    try testing.expect(description_header.marked);
    const left_header: *const CellHeader = @ptrFromInt(cell_of(rt, left));
    try testing.expect(left_header.marked);
    finish_collection(rt, &mark_stack);
}

test "finalize_cell leaves cells that are not objects alone" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const value = test_runtime.text(rt, "a string cell that has nothing to finalize");
    gc.finalize_cell(rt, cell_of(rt, value));
    try test_runtime.expect_text(rt, .{ .value = value }, "a string cell that has nothing to finalize");
}

// ---------------------------------------------------------------------------------------------
// Weak containers. Garbage is made in noinline helpers and the stack below the test's frame is
// scrubbed before collecting, so the conservative stack scan sees no stale pointer to it.
// ---------------------------------------------------------------------------------------------

const collection_table = @import("collection-table.zig");
const collections = @import("builtins/collections.zig");
const function = @import("function.zig");
const object_layout = @import("object-layout.zig");
const object = @import("object.zig");
const value_array = @import("value-array.zig");

//
// Returns a new empty plain object.
//
fn new_object(rt: *Runtime) Value {
    return test_runtime.construct(rt, "Object", &.{}).value;
}

//
// Overwrites a stretch of stack below the caller with zeros, so no dead frame keeps a pointer.
//
noinline fn scrub_stack() void {
    var buffer: [16384]u8 = undefined;
    @memset(@as([*]volatile u8, &buffer)[0..buffer.len], 0);
}

//
// Scrubs the stack, then collects.
//
fn collect_clean(rt: *Runtime) void {
    scrub_stack();
    gc.collect_garbage(rt);
}

noinline fn weak_ref_to_garbage(rt: *Runtime) Value {
    return test_runtime.construct(rt, "WeakRef", &.{new_object(rt)}).value;
}

noinline fn add_garbage_entry(rt: *Runtime, map: Value) !void {
    _ = try test_runtime.call_value(rt, "WeakMap.prototype.set", map, &.{ new_object(rt), new_object(rt) });
}

noinline fn add_garbage_member(rt: *Runtime, set: Value) !void {
    _ = try test_runtime.call_value(rt, "WeakSet.prototype.add", set, &.{new_object(rt)});
}

noinline fn add_garbage_symbol_entry(rt: *Runtime, map: Value) !void {
    const made = try test_runtime.call_value(rt, "Symbol", value_module.undefined_value, &.{});
    _ = try test_runtime.call_value(rt, "WeakMap.prototype.set", map, &.{ made, new_object(rt) });
}

//
// Registers a garbage target with `held` and `token`.
//
noinline fn register_garbage_target(rt: *Runtime, registry: Value, held: Value, token: Value) !void {
    _ = try test_runtime.call_value(rt, "FinalizationRegistry.prototype.register", registry, &.{ new_object(rt), held, token });
}

//
// Registers a live target with a garbage token.
//
noinline fn register_with_garbage_token(rt: *Runtime, registry: Value, target: Value) !void {
    _ = try test_runtime.call_value(rt, "FinalizationRegistry.prototype.register", registry, &.{ target, test_runtime.number(7), new_object(rt) });
}

//
// Whether a WeakRef still gives its target, in a frame of its own so the target is not left on
// the caller's stack.
//
noinline fn gives_an_object(rt: *Runtime, weak_ref: Value) !bool {
    return value_module.is_object(try test_runtime.call_value(rt, "WeakRef.prototype.deref", weak_ref, &.{}));
}

test "a WeakRef's target is cleared once nothing else reaches it, a reachable one stays" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    rt.stack_base = test_runtime.stack_base_of_test();
    const dead = weak_ref_to_garbage(rt);
    // Until the job that made a WeakRef ends, its target stays.
    collect_clean(rt);
    try testing.expect(try gives_an_object(rt, dead));
    try testing.expect(promise.run_jobs(rt) == null);
    const target = new_object(rt);
    const alive = test_runtime.construct(rt, "WeakRef", &.{target}).value;
    collect_clean(rt);
    try testing.expectEqual(value_module.undefined_value, try test_runtime.call_value(rt, "WeakRef.prototype.deref", dead, &.{}));
    try testing.expectEqual(target, try test_runtime.call_value(rt, "WeakRef.prototype.deref", alive, &.{}));
}

test "WeakMap entries die with their keys and values are marked through live keys (ephemerons)" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    rt.stack_base = test_runtime.stack_base_of_test();
    const empty_map = test_runtime.construct(rt, "WeakMap", &.{}).value;
    const map = test_runtime.construct(rt, "WeakMap", &.{}).value;
    try add_garbage_entry(rt, map);
    try add_garbage_symbol_entry(rt, map);
    // A chain written tail first: key -> middle -> last -> 42, so one pass cannot mark it all.
    try add_chain(rt, map);
    const key = new_object(rt);
    try add_chain_head(rt, map, key);
    collect_clean(rt);
    const table = collection_table.table_of(map);
    try testing.expectEqual(@as(u64, 3), table.collection.size);
    try testing.expectEqual(@as(u64, 0), collection_table.table_of(empty_map).collection.size);
    const middle = try test_runtime.call_value(rt, "WeakMap.prototype.get", map, &.{key});
    try testing.expect(value_module.is_object(middle));
    const last = try test_runtime.call_value(rt, "WeakMap.prototype.get", map, &.{middle});
    try testing.expect(value_module.is_object(last));
    const marker = try test_runtime.call_value(rt, "WeakMap.prototype.get", map, &.{last});
    try testing.expectEqual(test_runtime.number(42), marker);
}

//
// The values array a weak container holds, which the test keeps on its stack.
//
noinline fn entries_of(container: Value) u64 {
    return collection_table.table_of(container).collection.entries;
}

test "a word on the stack that points at a weak container's array keeps none of its values" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    rt.stack_base = test_runtime.stack_base_of_test();
    const map = test_runtime.construct(rt, "WeakMap", &.{}).value;
    const set = test_runtime.construct(rt, "WeakSet", &.{}).value;
    const registry = test_runtime.construct(rt, "FinalizationRegistry", &.{test_runtime.lookup(rt, "String")}).value;
    try add_garbage_entry(rt, map);
    try add_garbage_member(rt, set);
    try register_garbage_target(rt, registry, test_runtime.number(1), value_module.undefined_value);
    const layout = object_layout.layout_of(collections.RegistryObject, registry);
    var held = [3]u64{ entries_of(map), entries_of(set), layout.cells };
    std.mem.doNotOptimizeAway(&held);
    collect_clean(rt);
    std.mem.doNotOptimizeAway(&held);
    try testing.expectEqual(@as(u64, 0), collection_table.table_of(map).collection.size);
    try testing.expectEqual(@as(u64, 0), collection_table.table_of(set).collection.size);
    try testing.expectEqual(@as(u64, 0), layout.count);
}

//
// The chain's tail: middle -> last, last -> 42, both reachable only through the head's value.
// Kept in a global slot of this file until add_chain_head links it.
//
var chain_middle: Value = 0;

noinline fn add_chain(rt: *Runtime, map: Value) !void {
    const middle = new_object(rt);
    const last = new_object(rt);
    _ = try test_runtime.call_value(rt, "WeakMap.prototype.set", map, &.{ last, test_runtime.number(42) });
    _ = try test_runtime.call_value(rt, "WeakMap.prototype.set", map, &.{ middle, last });
    chain_middle = middle;
}

noinline fn add_chain_head(rt: *Runtime, map: Value, key: Value) !void {
    _ = try test_runtime.call_value(rt, "WeakMap.prototype.set", map, &.{ key, chain_middle });
    chain_middle = 0;
}

test "WeakSet members die when nothing else reaches them" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    rt.stack_base = test_runtime.stack_base_of_test();
    const set = test_runtime.construct(rt, "WeakSet", &.{}).value;
    try add_garbage_member(rt, set);
    const member = new_object(rt);
    _ = try test_runtime.call_value(rt, "WeakSet.prototype.add", set, &.{member});
    collect_clean(rt);
    try testing.expectEqual(@as(u64, 1), collection_table.table_of(set).collection.size);
    try testing.expectEqual(value_module.true_value, try test_runtime.call_value(rt, "WeakSet.prototype.has", set, &.{member}));
}

test "FinalizationRegistry queues cleanup(held) for dead targets and forgets dead tokens" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    rt.stack_base = test_runtime.stack_base_of_test();
    const calls = test_runtime.construct(rt, "Array", &.{}).value;
    const push = test_runtime.lookup(rt, "Array.prototype.push");
    const cleanup = try function.create_bound_function(rt, push, calls, &.{});
    const registry = test_runtime.construct(rt, "FinalizationRegistry", &.{cleanup}).value;
    const unused = test_runtime.construct(rt, "FinalizationRegistry", &.{cleanup}).value;
    const token = new_object(rt);
    const target = new_object(rt);
    const held = test_runtime.text(rt, "held value");
    try register_garbage_target(rt, registry, held, token);
    try register_with_garbage_token(rt, registry, target);
    _ = try test_runtime.call_value(rt, "FinalizationRegistry.prototype.register", registry, &.{ target, test_runtime.number(8), token });
    const jobs_before = rt.jobs.items.len;
    collect_clean(rt);
    try testing.expectEqual(jobs_before + 1, rt.jobs.items.len);
    const layout = object_layout.layout_of(collections.RegistryObject, registry);
    try testing.expectEqual(@as(u64, 2), layout.count);
    try testing.expectEqual(value_module.empty_value, value_array.values_of(layout.cells)[2]);
    try testing.expectEqual(@as(u64, 0), object_layout.layout_of(collections.RegistryObject, unused).count);
    try testing.expectEqual(@as(?Value, null), promise.run_jobs(rt));
    const length = try test_runtime.call_value(rt, "Array.prototype.at", calls, &.{test_runtime.number(0)});
    try testing.expectEqual(held, length);
    try testing.expectEqual(value_module.true_value, try test_runtime.call_value(rt, "FinalizationRegistry.prototype.unregister", registry, &.{token}));
    try testing.expectEqual(@as(u64, 1), layout.count);
}

test "is_live counts non-cells and addresses outside the heap as live" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    try testing.expect(gc.is_live(rt, test_runtime.number(1)));
    try testing.expect(gc.is_live(rt, value_module.from_pointer(value_module.tag_object, 0x10000)));
    gc.mark_without_tracing(0);
}

//
// The words an object of any class has past the four every object has, for the test below.
//
const ClassWordsObject = extern struct {
    object: object_layout.Object,
    words: [12]u64,
};

//
// Makes an object of `class`, rooted by `roots`, whose last word holds a string that nothing else
// holds, for the test below. Kept apart from it so no frame of the test holds the string.
//
noinline fn object_holding_string(rt: *Runtime, class: object_layout.ObjectClass, roots: []Value, index: usize) void {
    const made = object.allocate_object(rt, ClassWordsObject, class, value_module.null_value);
    roots[index] = object_layout.value_of_object(@ptrCast(made));
    made.words[made.words.len - 1] = test_runtime.text(rt, @tagName(class));
}

test "an object of every class keeps the values its own words hold through collections" {
    //
    // trace_object scans every word of an object past its first four, whatever its class, so a
    // class's layout needs only its values to be values or heap addresses. This holds that for
    // each class but the weak containers, which hold their words weakly and have tests of their
    // own above: a string in an object's last word survives two collections.
    //
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const classes = std.enums.values(object_layout.ObjectClass);
    var storage: [classes.len]Value = @splat(value_module.undefined_value);
    var roots: []Value = storage[0..];
    runtime_state.root_values(rt, &roots);
    defer runtime_state.unroot_values(rt, &roots);
    for (classes, 0..) |class, index| {
        switch (class) {
            .weak_map, .weak_set, .weak_ref, .finalization_registry => continue,
            else => object_holding_string(rt, class, roots, index),
        }
    }
    collect_clean(rt);
    collect_clean(rt);
    for (classes, 0..) |class, index| {
        switch (class) {
            .weak_map, .weak_set, .weak_ref, .finalization_registry => continue,
            else => {},
        }
        const made: *const ClassWordsObject = @ptrFromInt(roots[index] & value_module.payload_mask);
        const held = made.words[made.words.len - 1];
        try test_runtime.expect_text(rt, .{ .value = held }, @tagName(class));
    }
}
