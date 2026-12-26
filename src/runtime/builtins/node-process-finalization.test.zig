//
// Tests node-process-finalization.zig, node:internal/process/finalization, through the native
// module harness and process.finalization: the lazy getter and its setter, register and
// registerBeforeExit calling back with the object and the event's name when the event is
// emitted, the event listeners added and removed as references come and go, unregister by
// object and by the function register gives, and validateObject's refusal of a primitive.
//

const std = @import("std");
const define = @import("define.zig");
const function = @import("../function.zig");
const node_modules_test = @import("node-modules.test.zig");
const node_process_finalization = @import("node-process-finalization.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const runtime_state = @import("../runtime-state.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const Runtime = runtime_state.Runtime;
const Value = value_module.Value;
const undefined_value = value_module.undefined_value;
const text = test_runtime.text;

//
// Records its two arguments in the array in its second slot.
//
fn record(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const seen = define.slots_of(call.callee)[1];
    _ = try node_shared.array_push(rt, seen, define.argument(call, 0));
    _ = try node_shared.array_push(rt, seen, define.argument(call, 1));
    return undefined_value;
}

//
// Makes a recorder and its array.
//
fn recorder(rt: *Runtime, seen: *Value) Value {
    seen.* = node_shared.make_array(rt);
    const made = node_shared.make_plain_function(rt, record, "record", 2, node_shared.make_state(rt));
    define.slots_of(made)[1] = seen.*;
    return made;
}

//
// Returns process.listenerCount(event).
//
fn listener_count(rt: *Runtime, process: Value, event: []const u8) !f64 {
    const count = try node_shared.call_method(rt, process, "listenerCount", &.{text(rt, event)});
    return value_module.to_number_unchecked(count);
}

test "process.finalization is made lazily and a program may replace it" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const process = modules.export_of("node:process", "default");
    const first = try node_shared.property(rt, process, "finalization");
    try testing.expectEqual(first, try node_shared.property(rt, process, "finalization"));
    for ([_][]const u8{ "register", "registerBeforeExit", "unregister" }) |name| {
        try testing.expect(object.is_callable(try node_shared.property(rt, first, name)));
    }
    const replacement = object.create_plain_object(rt);
    try node_shared.set_property(rt, process, "finalization", replacement);
    try testing.expectEqual(replacement, try node_shared.property(rt, process, "finalization"));
    const create = modules.export_of("node:internal/process/finalization", "createFinalization");
    try testing.expect(try node_shared.property(rt, try function.call(rt, create, undefined_value, &.{}), "register") != undefined_value);
}

test "register calls back with the object and the event, and listens only while it holds a reference" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const process = modules.export_of("node:process", "default");
    const finalization = try node_shared.property(rt, process, "finalization");
    const exit_before = try listener_count(rt, process, "exit");
    const before_exit_before = try listener_count(rt, process, "beforeExit");
    var seen: Value = undefined;
    const callback = recorder(rt, &seen);
    const target = object.create_plain_object(rt);
    const other = object.create_plain_object(rt);
    _ = try node_shared.call_method(rt, finalization, "register", &.{ target, callback });
    _ = try node_shared.call_method(rt, finalization, "register", &.{ other, callback });
    try testing.expectEqual(exit_before + 1, try listener_count(rt, process, "exit"));
    const unregister = try node_shared.call_method(rt, finalization, "registerBeforeExit", &.{ other, callback });
    try testing.expectEqual(before_exit_before + 1, try listener_count(rt, process, "beforeExit"));
    _ = try function.call(rt, unregister, undefined_value, &.{});
    _ = try function.call(rt, unregister, undefined_value, &.{});
    try testing.expectEqual(before_exit_before, try listener_count(rt, process, "beforeExit"));
    _ = try node_shared.call_method(rt, finalization, "unregister", &.{other});
    try testing.expectEqual(exit_before + 1, try listener_count(rt, process, "exit"));
    _ = try node_shared.call_method(rt, process, "emit", &.{ text(rt, "exit"), test_runtime.number(0) });
    try testing.expectEqual(@as(u64, 2), try node_shared.array_length(rt, seen));
    try testing.expectEqual(target, try node_shared.array_at(rt, seen, 0));
    const event = try node_shared.array_at(rt, seen, 1);
    try testing.expect(value_module.is_string(event));
    _ = try node_shared.call_method(rt, process, "emit", &.{ text(rt, "exit"), test_runtime.number(0) });
    try testing.expectEqual(@as(u64, 2), try node_shared.array_length(rt, seen));
    const refused = test_runtime.outcome_of(rt, node_shared.call_method(rt, finalization, "register", &.{ test_runtime.number(42), callback }));
    try test_runtime.expect_thrown(rt, refused, "TypeError");
    const with_function = try node_shared.call_method(rt, finalization, "register", &.{ callback, callback });
    try testing.expect(object.is_callable(with_function));
}

test "events lists the two events in unregister's order" {
    try testing.expectEqualStrings("exit", node_process_finalization.events[0]);
    try testing.expectEqualStrings("beforeExit", node_process_finalization.events[1]);
}
