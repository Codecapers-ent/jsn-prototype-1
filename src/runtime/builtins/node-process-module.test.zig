//
// Tests node-process-module.zig: getOwn reading only the process's own properties, and the
// export name list, against a full runtime with a process object made by hand.
//

const std = @import("std");
const node_process_module = @import("node-process-module.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const undefined_value = value_module.undefined_value;

test "get_own reads an own property and gives undefined for an inherited one" {
    //
    // As realm.js's getOwn does: a property the object holds itself is read, and one it
    // inherits from its prototype, as the process inherits EventEmitter's methods, gives
    // undefined.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const prototype = object.create_plain_object(rt);
    node_shared.define_data(rt, prototype, "on", value_module.from_number(1), 7);
    const process = object.create_object(rt, prototype);
    node_shared.define_data(rt, process, "pid", value_module.from_number(42), 7);
    const pid = try node_process_module.get_own(rt, process, "pid");
    try testing.expectEqual(@as(f64, 42), value_module.to_number_unchecked(pid));
    try testing.expectEqual(undefined_value, try node_process_module.get_own(rt, process, "on"));
    try testing.expectEqual(undefined_value, try node_process_module.get_own(rt, process, "missing"));
}

test "the export name list holds the process's own keys and no EventEmitter method" {
    //
    // Sixty-two names, sorted as a module namespace sorts them, none of them a method the
    // process inherits from EventEmitter.prototype.
    //
    try testing.expectEqual(@as(usize, 62), node_process_module.value_export_names.len);
    for (node_process_module.value_export_names[1..], 0..) |name, position| {
        try testing.expect(std.mem.order(u8, node_process_module.value_export_names[position], name) == .lt);
    }
    const inherited = [_][]const u8{ "on", "once", "off", "emit", "addListener", "removeListener", "listeners" };
    for (node_process_module.value_export_names) |name| {
        for (inherited) |method| {
            try testing.expect(!std.mem.eql(u8, name, method));
        }
    }
}
