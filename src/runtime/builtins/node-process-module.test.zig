//
// Tests node-process-module.zig: the EventEmitter wrappers calling the method on the
// process with the arguments they were given, eventNames passing none, and the
// export name lists, against a full runtime with a process object made by hand.
//

const std = @import("std");
const node_process_module = @import("node-process-module.zig");
const define = @import("define.zig");
const function = @import("../function.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const runtime_state = @import("../runtime-state.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const Runtime = runtime_state.Runtime;
const Value = value_module.Value;
const undefined_value = value_module.undefined_value;

//
// A process method standing in for an EventEmitter one: gives the number of
// arguments it was called with, and records its `this` in the shared state.
//
fn record_call(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    node_shared.state_set(rt, state, "this", call.this);
    return value_module.from_number(@floatFromInt(call.arguments.len));
}

//
// Makes a process object with a recording method under each wrapper name and
// returns it, with the recording state in `recorded`.
//
fn make_process(rt: *Runtime, recorded: *Value) Value {
    const state = node_shared.make_state(rt);
    recorded.* = state;
    const process = object.create_plain_object(rt);
    for (node_process_module.wrapper_export_names) |name| {
        const method = node_shared.make_plain_function(rt, record_call, name, 0, state);
        node_shared.define_data(rt, process, name, method, 7);
    }
    return process;
}

test "wrappers call the method on the process with their arguments" {
    //
    // A wrapper passes its arguments on and calls with the process as `this`, and
    // reading the method at call time means a replaced method is the one called.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var recorded: Value = undefined_value;
    const process = make_process(rt, &recorded);
    const on = node_process_module.make_wrapper(rt, process, "on");
    const count = try function.call(rt, on, undefined_value, &.{
        node_shared.text_value(rt, "exit"),
        on,
    });
    try testing.expectEqual(@as(f64, 2), value_module.to_number_unchecked(count));
    try testing.expectEqual(process, try node_shared.state_get(rt, recorded, "this"));
    try testing.expect(node_process_module.is_named(rt, node_shared.text_value(rt, "on"), "on"));
    try testing.expect(!node_process_module.is_named(rt, node_shared.text_value(rt, "on"), "off"));
}

test "the eventNames wrapper passes no arguments" {
    //
    // eventNames takes none, as its arrow function in the JavaScript module passed
    // none on, whatever the wrapper was given.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var recorded: Value = undefined_value;
    const process = make_process(rt, &recorded);
    const event_names = node_process_module.make_wrapper(rt, process, "eventNames");
    const count = try function.call(rt, event_names, undefined_value, &.{
        value_module.from_number(1),
    });
    try testing.expectEqual(@as(f64, 0), value_module.to_number_unchecked(count));
    try testing.expectEqual(process, try node_shared.state_get(rt, recorded, "this"));
}

test "the export name lists hold the destructured names and the wrappers" {
    //
    // Fifty-eight names come from the process object itself and fifteen are
    // wrappers, with no name in both lists.
    //
    try testing.expectEqual(@as(usize, 58), node_process_module.value_export_names.len);
    try testing.expectEqual(@as(usize, 15), node_process_module.wrapper_export_names.len);
    for (node_process_module.value_export_names) |name| {
        for (node_process_module.wrapper_export_names) |wrapper| {
            try testing.expect(!std.mem.eql(u8, name, wrapper));
        }
    }
}
