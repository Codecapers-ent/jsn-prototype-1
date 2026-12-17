//
// Tests node-process.zig: the natives the process global calls directly, and the hooks
// through which the runtime runs its tick queue and its 'beforeExit' and 'exit' events.
//

const std = @import("std");
const array = @import("../array.zig");
const define = @import("define.zig");
const heap = @import("../heap.zig");
const node_process = @import("node-process.zig");
const object = @import("../object.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Value = value_module.Value;
const number = test_runtime.number;
const undefined_value = value_module.undefined_value;

//
// Calls a native with arguments.
//
fn call_native(rt: *Runtime, native: anytype, arguments: []const Value) test_runtime.Outcome {
    const native_call: NativeCall = .{ .callee = undefined_value, .this = undefined_value, .arguments = arguments, .new_target = undefined_value };
    return test_runtime.outcome_of(rt, native(rt, &native_call));
}

//
// Returns the number at `index` of a dense array.
//
fn element(value: Value, index: usize) f64 {
    return value_module.to_number_unchecked(array.dense_elements_of(value)[index]);
}

test "arch_name gives node's names" {
    try testing.expectEqualStrings("x64", node_process.arch_name(.x86_64));
    try testing.expectEqualStrings("arm64", node_process.arch_name(.aarch64));
    try testing.expectEqualStrings("riscv64", node_process.arch_name(.riscv64));
}

test "hrtime_pair splits nanoseconds into seconds and nanoseconds" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const pair = node_process.hrtime_pair(rt, 12 * std.time.ns_per_s + 345);
    try testing.expectEqual(@as(f64, 12), element(pair, 0));
    try testing.expectEqual(@as(f64, 345), element(pair, 1));
    const zero = node_process.hrtime_pair(rt, 0);
    try testing.expectEqual(@as(f64, 0), element(zero, 0));
    try testing.expectEqual(@as(f64, 0), element(zero, 1));
}

test "elapsed_seconds counts forward and never below zero" {
    try testing.expectEqual(@as(f64, 1.5), node_process.elapsed_seconds(1_000_000_000, 2_500_000_000));
    try testing.expectEqual(@as(f64, 0), node_process.elapsed_seconds(5, 5));
    try testing.expectEqual(@as(f64, 0), node_process.elapsed_seconds(9, 3));
}

test "hrtime, uptime and memoryUsage read the clocks and the heap" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const first = call_native(rt, node_process.hrtime, &.{}).value;
    const second = call_native(rt, node_process.hrtime, &.{}).value;
    const first_ns = element(first, 0) * 1e9 + element(first, 1);
    const second_ns = element(second, 0) * 1e9 + element(second, 1);
    try testing.expect(second_ns >= first_ns);
    try testing.expect(element(first, 1) < 1e9);
    const up = call_native(rt, node_process.uptime, &.{}).value;
    try testing.expect(value_module.to_number_unchecked(up) >= 0);
    const usage = call_native(rt, node_process.memory_usage, &.{}).value;
    try testing.expect(element(usage, 0) > 0);
    try testing.expectEqual(element(usage, 0), element(usage, 1));
    try testing.expect(element(usage, 2) <= element(usage, 1));
}

test "heap_usage adds chunks and large cells and keeps used within total" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const usage = node_process.heap_usage(&rt.heap);
    try testing.expect(usage.total >= rt.heap.chunk_starts.items.len * heap.chunk_length);
    try testing.expect(usage.used <= usage.total);
    var copy = rt.heap;
    copy.live_bytes = usage.total * 4;
    try testing.expectEqual(usage.total, node_process.heap_usage(&copy).used);
}

test "writeStream writes strings and bytes and checks the stream" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    try testing.expectEqual(value_module.true_value, call_native(rt, node_process.write_stream, &.{ number(2), test_runtime.text(rt, "") }).value);
    const empty = array.create_array(rt, 0);
    try test_runtime.expect_thrown(rt, call_native(rt, node_process.write_stream, &.{ number(2), empty }), "TypeError");
    try test_runtime.expect_thrown(rt, call_native(rt, node_process.write_stream, &.{ number(3), test_runtime.text(rt, "x") }), "TypeError");
    try test_runtime.expect_thrown(rt, call_native(rt, node_process.write_stream, &.{ test_runtime.text(rt, "1"), test_runtime.text(rt, "x") }), "TypeError");
    try testing.expectEqual(platform_stream(.standard_output), try node_process.stream_of(rt, number(1)));
    try testing.expectEqual(platform_stream(.standard_error), try node_process.stream_of(rt, number(2)));
}

fn platform_stream(stream: @import("../platform.zig").Stream) @import("../platform.zig").Stream {
    return stream;
}

test "exit_status keeps the low 8 bits of the integer part" {
    try testing.expectEqual(@as(u8, 0), node_process.exit_status(0));
    try testing.expectEqual(@as(u8, 4), node_process.exit_status(4.9));
    try testing.expectEqual(@as(u8, 255), node_process.exit_status(-1));
    try testing.expectEqual(@as(u8, 1), node_process.exit_status(257));
    try testing.expectEqual(@as(u8, 0), node_process.exit_status(std.math.nan(f64)));
    try testing.expectEqual(@as(u8, 0), node_process.exit_status(std.math.inf(f64)));
    try testing.expectEqual(@as(u8, 0), node_process.exit_status(1e300));
}

test "the hooks do nothing until set, then run the process's functions" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    try testing.expectEqual(false, try node_process.run_ticks(rt));
    try node_process.run_before_exit(rt);
    try testing.expectEqual(@as(u8, 3), try node_process.run_exit(rt, 3));

    // Object.is() with no arguments is true and Math.sign(5) is 1. The process global sets
    // the hooks on the runtime directly, as here.
    const is = test_runtime.lookup(rt, "Object.is");
    const sign = test_runtime.lookup(rt, "Math.sign");
    rt.tick_hook = is;
    rt.before_exit_hook = is;
    rt.exit_hook = sign;
    rt.write_failed_hook = is;
    try testing.expectEqual(true, try node_process.run_ticks(rt));
    try node_process.run_before_exit(rt);
    try testing.expectEqual(rt.write_failed_hook, is);
    try testing.expectEqual(@as(u8, 1), try node_process.run_exit(rt, 5));
    // run_exit clears the hooks, so the event is emitted once.
    try testing.expectEqual(undefined_value, rt.exit_hook);
    try testing.expectEqual(false, try node_process.run_ticks(rt));
    try testing.expectEqual(@as(u8, 5), try node_process.run_exit(rt, 5));

    // A hook that gives no number leaves the status, and one that throws passes the exception on.
    rt.tick_hook = is;
    rt.before_exit_hook = is;
    rt.exit_hook = is;
    rt.write_failed_hook = is;
    try testing.expectEqual(@as(u8, 6), try node_process.run_exit(rt, 6));
    const throws = test_runtime.lookup(rt, "Symbol.prototype.toString");
    rt.tick_hook = throws;
    rt.before_exit_hook = throws;
    rt.exit_hook = throws;
    rt.write_failed_hook = throws;
    try testing.expectError(error.Thrown, node_process.run_ticks(rt));
    rt.pending_exception = undefined_value;
    try testing.expectError(error.Thrown, node_process.run_before_exit(rt));
    rt.pending_exception = undefined_value;
    try testing.expectError(error.Thrown, node_process.run_exit(rt, 0));
    rt.pending_exception = undefined_value;
    rt.tick_hook = undefined_value;
    rt.before_exit_hook = undefined_value;
    rt.exit_hook = undefined_value;
    rt.write_failed_hook = undefined_value;
    _ = string;
}

test "environment names and entries" {
    //
    // A name is empty or holds an equals sign is refused, an entry splits at its
    // first equals sign after a leading one, and Windows names compare without case.
    //
    try testing.expect(node_process.is_environment_name("PATH"));
    try testing.expect(!node_process.is_environment_name(""));
    try testing.expect(!node_process.is_environment_name("A=B"));
    const entry = node_process.split_environment_entry("A=b=c");
    try testing.expectEqualStrings("A", entry.name);
    try testing.expectEqualStrings("b=c", entry.value);
    const drive = node_process.split_environment_entry("=C:=C:\\work");
    try testing.expectEqualStrings("=C:", drive.name);
    try testing.expectEqualStrings("C:\\work", drive.value);
    const bare = node_process.split_environment_entry("NAME");
    try testing.expectEqualStrings("NAME", bare.name);
    try testing.expectEqualStrings("", bare.value);
    try testing.expect(node_process.environment_names_equal("Path", "PATH", true));
    try testing.expect(!node_process.environment_names_equal("Path", "PATH", false));
}

test "octal masks, cpu differences and error descriptions" {
    //
    // An octal string parses, other text does not, a cpu difference never goes
    // below zero, and known error names have node's descriptions.
    //
    try testing.expectEqual(@as(?u32, 0o022), node_process.parse_octal_mask("022"));
    try testing.expectEqual(@as(?u32, 0), node_process.parse_octal_mask("0"));
    try testing.expectEqual(@as(?u32, null), node_process.parse_octal_mask(""));
    try testing.expectEqual(@as(?u32, null), node_process.parse_octal_mask("08"));
    try testing.expectEqual(@as(?u32, null), node_process.parse_octal_mask("77777777777"));
    try testing.expectEqual(@as(f64, 30), node_process.cpu_usage_difference(100, 70));
    try testing.expectEqual(@as(f64, 0), node_process.cpu_usage_difference(100, 100));
    try testing.expectEqual(@as(f64, 0), node_process.cpu_usage_difference(100, 250));
    try testing.expectEqualStrings(
        "no such file or directory",
        node_process.error_description("ENOENT"),
    );
    try testing.expectEqualStrings("unknown error", node_process.error_description("EWHAT"));
}

test "encoding names and chunk text" {
    //
    // Node's encoding spellings are taken in any case, and bytes become the hex and
    // base64 text a stdin chunk in those encodings holds.
    //
    try testing.expect(node_process.is_encoding_name("utf8"));
    try testing.expect(node_process.is_encoding_name("UTF-8"));
    try testing.expect(node_process.is_encoding_name("base64url"));
    try testing.expect(!node_process.is_encoding_name("bogus"));
    var hex: std.ArrayList(u8) = .empty;
    defer hex.deinit(testing.allocator);
    try node_process.append_hex(&hex, testing.allocator, &.{ 0x00, 0xab, 0xff });
    try testing.expectEqualStrings("00abff", hex.items);
    var base64: std.ArrayList(u8) = .empty;
    defer base64.deinit(testing.allocator);
    try node_process.append_base64(&base64, testing.allocator, "hello", false);
    try testing.expectEqualStrings("aGVsbG8=", base64.items);
    var url: std.ArrayList(u8) = .empty;
    defer url.deinit(testing.allocator);
    try node_process.append_base64(&url, testing.allocator, &.{ 0xfb, 0xff }, true);
    try testing.expectEqualStrings("-_8", url.items);
    var empty: std.ArrayList(u8) = .empty;
    defer empty.deinit(testing.allocator);
    try node_process.append_base64(&empty, testing.allocator, "", false);
    try testing.expectEqualStrings("", empty.items);
}
