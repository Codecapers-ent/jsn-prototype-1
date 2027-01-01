//
// Tests node-process-stdin.zig through the native module harness, as a compiled program reads
// process.stdin. What standard input is depends on how the tests run, so these check what holds
// for every kind and start no read. examples/node/process/stdin-waiting.js reads.
//

const std = @import("std");
const node_modules_test = @import("node-modules.test.zig");
const node_shared = @import("node-shared.zig");
const test_runtime = @import("../test-runtime.zig");
const u = @import("node-undici-shared.zig");
const value_module = @import("../value.zig");

const testing = std.testing;

test "process.stdin is one readable stream of descriptor 0" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const process = modules.export_of("node:process", "default");
    const stdin = try u.get(rt, process, "stdin");
    try testing.expectEqual(stdin, try u.get(rt, process, "stdin"));
    try testing.expectEqual(stdin, try u.call(rt, process, "openStdin", &.{}));
    try testing.expectEqual(u.number(0), try u.get(rt, stdin, "fd"));
    try testing.expectEqual(value_module.false_value, try u.call(rt, stdin, "isPaused", &.{}));
    try testing.expectEqual(stdin, try u.call(rt, stdin, "setEncoding", &.{u.text(rt, "utf8")}));
    try testing.expect(u.is_text(rt, try u.get(rt, stdin, "readableEncoding"), "utf8"));
    _ = try u.call(rt, stdin, "pause", &.{});
    try testing.expectEqual(value_module.true_value, try u.call(rt, stdin, "isPaused", &.{}));
    _ = try node_shared.call_method(rt, stdin, "destroy", &.{});
    try testing.expectEqual(value_module.true_value, try u.get(rt, stdin, "destroyed"));
}
