//
// Tests runtime-state.zig.
//

const std = @import("std");
const runtime_state = @import("runtime-state.zig");
const string = @import("string.zig");
const symbol = @import("symbol.zig");
const test_runtime = @import("test-runtime.zig");
const value_module = @import("value.zig");

const testing = std.testing;

test "name_text gives the tag name, and the empty string for empty" {
    try testing.expectEqualStrings("length", runtime_state.name_text(.length));
    try testing.expectEqualStrings("prototype", runtime_state.name_text(.prototype));
    try testing.expectEqualStrings("", runtime_state.name_text(.empty));
}

test "intrinsic, well_known_symbol and name_value read the realm's tables" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    const global = runtime_state.intrinsic(rt, .global_object);
    try testing.expect(value_module.is_object(global));
    try testing.expect(global != runtime_state.intrinsic(rt, .object_prototype));
    const iterator = runtime_state.well_known_symbol(rt, .iterator);
    try testing.expect(value_module.is_symbol(iterator));
    try testing.expect(string.equals_latin1(rt, symbol.description_of(iterator), "Symbol.iterator"));
    const length = runtime_state.name_value(rt, .length);
    try testing.expect(string.equals_latin1(rt, length, "length"));
    try testing.expectEqual(length, runtime_state.name_value(rt, .length));
}

test "throw_value stores the pending exception and result_of turns it into the marker" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const rt = harness.rt;
    rt.pending_is_return = 1;
    const thrown = test_runtime.number(3);
    const failure: runtime_state.Thrown!value_module.Value = runtime_state.throw_value(rt, thrown);
    try testing.expectError(error.Thrown, failure);
    try testing.expectEqual(thrown, rt.pending_exception);
    try testing.expectEqual(@as(u64, 0), rt.pending_is_return);
    try testing.expectEqual(value_module.exception_value, runtime_state.result_of(failure));
    const success: runtime_state.Thrown!value_module.Value = thrown;
    try testing.expectEqual(thrown, runtime_state.result_of(success));
}

test "checked turns the exception marker into error.Thrown and passes other values" {
    try testing.expectError(error.Thrown, runtime_state.checked(value_module.exception_value));
    try testing.expectEqual(value_module.undefined_value, try runtime_state.checked(value_module.undefined_value));
}

test "system_allocator allocates from the runtime's system memory" {
    var harness: test_runtime.TestRuntime = undefined;
    harness.init();
    defer harness.deinit();
    const gpa = runtime_state.system_allocator(harness.rt);
    const block = try gpa.alloc(u64, 4);
    block[3] = 9;
    try testing.expectEqual(@as(u64, 9), block[3]);
    gpa.free(block);
}
