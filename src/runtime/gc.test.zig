//
// Tests gc.zig.
//

const std = @import("std");
const gc = @import("gc.zig");
const heap_module = @import("heap.zig");
const intern = @import("intern.zig");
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
    rt.stack_base = @frameAddress();
    var kept: Value = test_runtime.text(rt, "a string kept alive by the native stack");
    const slot: *volatile Value = &kept;
    gc.collect_garbage(rt);
    gc.collect_garbage(rt);
    const outcome: test_runtime.Outcome = .{ .value = slot.* };
    try test_runtime.expect_text(rt, outcome, "a string kept alive by the native stack");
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
