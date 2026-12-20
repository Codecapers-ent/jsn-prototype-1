//
// Tests node-v8.zig: the exports and their order, the version tag, the heap statistics
// with node's keys taken from jsn's heap, the heap spaces, the code and C++ heap
// statistics, and the argument checks of setFlagsFromString and
// isStringOneByteRepresentation.
//

const std = @import("std");
const define = @import("define.zig");
const event_loop = @import("../event-loop.zig");
const function = @import("../function.zig");
const gc = @import("../gc.zig");
const heap_module = @import("../heap.zig");
const node_modules_test = @import("node-modules.test.zig");
const node_shared = @import("node-shared.zig");
const node_v8 = @import("node-v8.zig");
const object = @import("../object.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const Runtime = runtime_state.Runtime;
const Value = value_module.Value;
const undefined_value = value_module.undefined_value;

fn text(rt: *Runtime, bytes: []const u8) Value {
    return string.string_from_latin1(rt, bytes);
}

fn get(rt: *Runtime, target: Value, name: []const u8) !Value {
    return object.get_property(rt, target, define.key_of(rt, name));
}

fn number_of(rt: *Runtime, target: Value, name: []const u8) !f64 {
    const value = try get(rt, target, name);
    try testing.expect(value_module.is_number(value));
    return value_module.to_number_unchecked(value);
}

fn expect_code(rt: *Runtime, result: runtime_state.Thrown!Value, code: []const u8) !void {
    const outcome = test_runtime.outcome_of(rt, result);
    try testing.expect(outcome == .thrown);
    const found = try get(rt, outcome.thrown, "code");
    try testing.expect(string.equals_latin1(rt, found, code));
}

// The own keys of `target`, in order, as Object.keys gives them.
fn expect_keys(rt: *Runtime, target: Value, expected: []const []const u8) !void {
    const keys = object.keys_of(try object.own_property_keys(rt, target));
    try testing.expectEqual(expected.len, keys.len);
    for (expected, keys) |name, key| {
        try testing.expect(string.equals_latin1(rt, key, name));
    }
}

test "node:v8 exports its functions in lib/v8.js's order, in the default object too" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const default_export = modules.export_of("node:v8", "default");
    try expect_keys(rt, default_export, &node_v8.export_names);
    for (node_v8.export_names) |name| {
        const named = modules.export_of("node:v8", name);
        try testing.expectEqual(named, try get(rt, default_export, name));
        if (std.mem.eql(u8, name, "promiseHooks")) {
            // promiseHooks is lib/internal/promise_hooks.js's exports object.
            try testing.expect(value_module.is_object(named) and !object.is_callable(named));
            try expect_keys(rt, named, &.{ "createHook", "onInit", "onBefore", "onAfter", "onSettled" });
            continue;
        }
        if (std.mem.eql(u8, name, "startupSnapshot")) {
            // startupSnapshot is lib/internal/v8/startup_snapshot.js's namespace.
            try testing.expect(value_module.is_object(named) and !object.is_callable(named));
            try expect_keys(rt, named, &.{ "addDeserializeCallback", "addSerializeCallback", "setDeserializeMainFunction", "isBuildingSnapshot" });
            continue;
        }
        try testing.expect(object.is_callable(named));
        try testing.expect(string.equals_latin1(rt, try get(rt, named, "name"), name));
    }
}

test "cachedDataVersionTag gives the same unsigned 32-bit tag on every call" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const tag_function = modules.export_of("node:v8", "cachedDataVersionTag");
    const first = try function.call(rt, tag_function, undefined_value, &.{});
    const second = try function.call(rt, tag_function, undefined_value, &.{});
    try testing.expectEqual(first, second);
    try testing.expectEqual(@as(f64, @floatFromInt(node_v8.version_tag())), value_module.to_number_unchecked(first));
    // FNV-1a of the empty text is its offset basis, so the tag hashed the text.
    try testing.expect(node_v8.version_tag() != 0x811c9dc5);
}

test "getHeapStatistics gives node's fifteen keys from jsn's heap" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const statistics = try function.call(rt, modules.export_of("node:v8", "getHeapStatistics"), undefined_value, &.{});
    try expect_keys(rt, statistics, &.{
        "total_heap_size",           "total_heap_size_executable",  "total_physical_size",
        "total_available_size",      "used_heap_size",              "heap_size_limit",
        "malloced_memory",           "peak_malloced_memory",        "does_zap_garbage",
        "number_of_native_contexts", "number_of_detached_contexts", "total_global_handles_size",
        "used_global_handles_size",  "external_memory",             "total_allocated_bytes",
    });
    const total = try number_of(rt, statistics, "total_heap_size");
    const used = try number_of(rt, statistics, "used_heap_size");
    const limit = try number_of(rt, statistics, "heap_size_limit");
    try testing.expect(total > 0);
    try testing.expect(used > 0);
    try testing.expect(used <= total);
    try testing.expect(limit >= total);
    try testing.expectEqual(limit - used, try number_of(rt, statistics, "total_available_size"));
    try testing.expectEqual(total, try number_of(rt, statistics, "total_physical_size"));
    try testing.expectEqual(@as(f64, 0), try number_of(rt, statistics, "total_heap_size_executable"));
    try testing.expectEqual(@as(f64, 1), try number_of(rt, statistics, "number_of_native_contexts"));
    try testing.expectEqual(@as(f64, 0), try number_of(rt, statistics, "external_memory"));
    const malloced = try number_of(rt, statistics, "malloced_memory");
    try testing.expect(malloced > 0);
    try testing.expect(try number_of(rt, statistics, "peak_malloced_memory") >= malloced);
    // Allocating more raises the bytes allocated.
    const allocated = try number_of(rt, statistics, "total_allocated_bytes");
    _ = node_shared.make_array(rt);
    const later = try function.call(rt, modules.export_of("node:v8", "getHeapStatistics"), undefined_value, &.{});
    try testing.expect(try number_of(rt, later, "total_allocated_bytes") > allocated);
}

test "getHeapSpaceStatistics reports jsn's small cells as old_space and large cells as large_object_space" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    // A string over the largest small cell is a large cell.
    const big = [_]u8{'x'} ** (heap_module.largest_small_cell + 16);
    const large_string = text(rt, &big);
    const spaces = try function.call(rt, modules.export_of("node:v8", "getHeapSpaceStatistics"), undefined_value, &.{});
    try testing.expectEqual(@as(u64, node_v8.heap_space_names.len), try node_shared.array_length(rt, spaces));
    var sum_size: f64 = 0;
    for (node_v8.heap_space_names, 0..) |name, index| {
        const entry = try node_shared.array_at(rt, spaces, index);
        try expect_keys(rt, entry, &.{ "space_name", "space_size", "space_used_size", "space_available_size", "physical_space_size" });
        try testing.expect(string.equals_latin1(rt, try get(rt, entry, "space_name"), name));
        const size = try number_of(rt, entry, "space_size");
        const used = try number_of(rt, entry, "space_used_size");
        const available = try number_of(rt, entry, "space_available_size");
        try testing.expectEqual(size, try number_of(rt, entry, "physical_space_size"));
        try testing.expectEqual(size, used + available);
        sum_size += size;
        if (index == node_v8.old_space_index) {
            try testing.expect(size > 0);
            try testing.expect(used > 0);
        } else if (index == node_v8.large_object_space_index) {
            try testing.expect(size >= big.len);
            try testing.expectEqual(@as(f64, 0), available);
        } else {
            try testing.expectEqual(@as(f64, 0), size);
        }
    }
    try testing.expect(string.length_of(large_string) == big.len);
    const statistics = try function.call(rt, modules.export_of("node:v8", "getHeapStatistics"), undefined_value, &.{});
    try testing.expect(try number_of(rt, statistics, "total_heap_size") >= sum_size);
}

test "getHeapCodeStatistics gives node's four keys, all 0 in jsn" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const statistics = try function.call(rt, modules.export_of("node:v8", "getHeapCodeStatistics"), undefined_value, &.{});
    const keys = [_][]const u8{ "code_and_metadata_size", "bytecode_and_metadata_size", "external_script_source_size", "cpu_profiler_metadata_size" };
    try expect_keys(rt, statistics, &keys);
    for (keys) |name| {
        try testing.expectEqual(@as(f64, 0), try number_of(rt, statistics, name));
    }
}

test "getCppHeapStatistics checks its type and gives an empty C++ heap" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const cpp = modules.export_of("node:v8", "getCppHeapStatistics");
    const detailed = try function.call(rt, cpp, undefined_value, &.{});
    try expect_keys(rt, detailed, &.{ "committed_size_bytes", "resident_size_bytes", "used_size_bytes", "space_statistics", "type_names", "detail_level" });
    try testing.expectEqual(value_module.null_value, try object.get_prototype_of(rt, detailed));
    try testing.expect(string.equals_latin1(rt, try get(rt, detailed, "detail_level"), "detailed"));
    try testing.expectEqual(@as(u64, 0), try node_shared.array_length(rt, try get(rt, detailed, "space_statistics")));
    const brief = try function.call(rt, cpp, undefined_value, &.{text(rt, "brief")});
    try testing.expect(string.equals_latin1(rt, try get(rt, brief, "detail_level"), "brief"));
    try testing.expectEqual(@as(f64, 0), try number_of(rt, brief, "used_size_bytes"));
    try expect_code(rt, function.call(rt, cpp, undefined_value, &.{text(rt, "full")}), "ERR_INVALID_ARG_VALUE");
}

test "setFlagsFromString and isStringOneByteRepresentation check their arguments" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const set_flags = modules.export_of("node:v8", "setFlagsFromString");
    try testing.expectEqual(undefined_value, try function.call(rt, set_flags, undefined_value, &.{text(rt, "--trace-gc")}));
    try expect_code(rt, function.call(rt, set_flags, undefined_value, &.{value_module.from_number(1)}), "ERR_INVALID_ARG_TYPE");
    const one_byte = modules.export_of("node:v8", "isStringOneByteRepresentation");
    try testing.expectEqual(value_module.true_value, try function.call(rt, one_byte, undefined_value, &.{text(rt, "caf\xe9")}));
    const wide = string.string_from_utf16(rt, &.{ 0x48, 0x2603 });
    try testing.expectEqual(value_module.false_value, try function.call(rt, one_byte, undefined_value, &.{wide}));
    // A rope of two one-byte halves is one byte; one with a wide half is not.
    const long = text(rt, "abcdefghijklmnopqrstuvwxyz0123456789");
    const rope = try string.concat(rt, long, long);
    try testing.expectEqual(value_module.true_value, try function.call(rt, one_byte, undefined_value, &.{rope}));
    const wide_long = string.string_from_utf16(rt, &([_]u16{0x2603} ** 30));
    const mixed = try string.concat(rt, long, wide_long);
    try testing.expectEqual(value_module.false_value, try function.call(rt, one_byte, undefined_value, &.{mixed}));
    try expect_code(rt, function.call(rt, one_byte, undefined_value, &.{}), "ERR_INVALID_ARG_TYPE");
}

test "heap_figures counts used small cells and large cells" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const before = heap_module.heap_figures(&rt.heap);
    _ = object.create_plain_object(rt);
    const after = heap_module.heap_figures(&rt.heap);
    try testing.expect(after.small_used > before.small_used);
    try testing.expect(after.small_used <= after.small_committed);
    for (node_v8.heap_space_names, 0..) |_, index| {
        const space = node_v8.space_statistics(rt, index);
        try testing.expectEqual(space.space_size, space.space_used_size + space.space_available_size);
    }
}

fn dummy_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    _ = rt;
    _ = call;
    return undefined_value;
}

test "queryObjects counts and inspects the live objects whose prototype chain holds the constructor's prototype" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const query = modules.export_of("node:v8", "queryObjects");
    const constructor = node_shared.make_plain_function(rt, dummy_body, "Widget", 0, object.create_plain_object(rt));
    const prototype = try get(rt, constructor, "prototype");
    // Two instances, a subclass prototype and an object inheriting through it, kept alive
    // from a global; the prototype itself is not counted.
    const kept = node_shared.make_array(rt);
    const sub_prototype = object.create_object(rt, prototype);
    _ = try node_shared.array_push(rt, kept, object.create_object(rt, prototype));
    _ = try node_shared.array_push(rt, kept, object.create_object(rt, prototype));
    _ = try node_shared.array_push(rt, kept, sub_prototype);
    _ = try node_shared.array_push(rt, kept, object.create_object(rt, sub_prototype));
    node_shared.define_global(rt, "keptWidgets", kept, false);
    const count = try function.call(rt, query, undefined_value, &.{constructor});
    try testing.expectEqual(@as(f64, 4), value_module.to_number_unchecked(count));
    const options = object.create_plain_object(rt);
    try object.set_property(rt, options, define.key_of(rt, "format"), text(rt, "summary"));
    const summary = try function.call(rt, query, undefined_value, &.{ constructor, options });
    try testing.expectEqual(@as(u64, 4), try node_shared.array_length(rt, summary));
    try testing.expect(value_module.is_string(try node_shared.array_at(rt, summary, 0)));
    // A constructor whose prototype is not an object finds nothing.
    const arrow = node_shared.make_plain_function(rt, dummy_body, "f", 0, object.create_plain_object(rt));
    try object.set_property(rt, arrow, define.key_of(rt, "prototype"), value_module.from_number(1));
    try testing.expectEqual(@as(f64, 0), value_module.to_number_unchecked(try function.call(rt, query, undefined_value, &.{arrow})));
    try expect_code(rt, function.call(rt, query, undefined_value, &.{value_module.from_number(1)}), "ERR_INVALID_ARG_TYPE");
    try expect_code(rt, function.call(rt, query, undefined_value, &.{ constructor, value_module.from_number(1) }), "ERR_INVALID_ARG_TYPE");
    const bad = object.create_plain_object(rt);
    try object.set_property(rt, bad, define.key_of(rt, "format"), text(rt, "list"));
    try expect_code(rt, function.call(rt, query, undefined_value, &.{ constructor, bad }), "ERR_INVALID_ARG_VALUE");
    try testing.expect(!node_v8.prototype_chain_has(prototype, prototype));
}

fn call_method(rt: *Runtime, target: Value, name: []const u8, arguments: []const Value) !Value {
    return function.call(rt, try get(rt, target, name), target, arguments);
}

// A Set and its add method bound to it, which records the first argument of each call.
fn recorder(rt: *Runtime) ![2]Value {
    const set_class = test_runtime.lookup(rt, "Set");
    const seen = try function.construct(rt, set_class, &.{}, set_class);
    return .{ seen, try call_method(rt, try get(rt, seen, "add"), "bind", &.{seen}) };
}

fn size_of(rt: *Runtime, set: Value) !f64 {
    return number_of(rt, set, "size");
}

test "promiseHooks calls its hooks as promises are made and settle, until they are stopped" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const hooks = modules.export_of("node:v8", "promiseHooks");
    const init = try recorder(rt);
    const before = try recorder(rt);
    const after = try recorder(rt);
    const settled = try recorder(rt);
    const second = try recorder(rt);
    const options = object.create_plain_object(rt);
    try node_shared.set_property(rt, options, "init", init[1]);
    try node_shared.set_property(rt, options, "before", before[1]);
    try node_shared.set_property(rt, options, "after", after[1]);
    try node_shared.set_property(rt, options, "settled", settled[1]);
    const stop_all = try call_method(rt, hooks, "createHook", &.{options});
    // A second init hook makes the run-all path call both.
    const stop_second = try call_method(rt, hooks, "onInit", &.{second[1]});
    const promise_class = test_runtime.lookup(rt, "Promise");
    const resolved = try call_method(rt, promise_class, "resolve", &.{value_module.from_number(1)});
    const chained = try call_method(rt, resolved, "then", &.{try get(rt, test_runtime.lookup(rt, "Number"), "isFinite")});
    _ = chained;
    try testing.expectEqual(event_loop.Outcome.completed, event_loop.drain_microtasks(rt));
    try testing.expect(try size_of(rt, init[0]) >= 2);
    try testing.expect(try size_of(rt, second[0]) >= 2);
    try testing.expect(try size_of(rt, before[0]) >= 1);
    try testing.expect(try size_of(rt, after[0]) >= 1);
    try testing.expect(try size_of(rt, settled[0]) >= 1);
    _ = try function.call(rt, stop_second, undefined_value, &.{});
    _ = try function.call(rt, stop_second, undefined_value, &.{});
    _ = try function.call(rt, stop_all, undefined_value, &.{});
    const counted = try size_of(rt, init[0]);
    _ = try call_method(rt, promise_class, "resolve", &.{value_module.from_number(2)});
    try testing.expectEqual(counted, try size_of(rt, init[0]));
    // Each use function gives its own stop function.
    for ([_][]const u8{ "onBefore", "onAfter", "onSettled" }) |name| {
        const stop = try call_method(rt, hooks, name, &.{init[1]});
        _ = try function.call(rt, stop, undefined_value, &.{});
    }
    try expect_code(rt, call_method(rt, hooks, "onInit", &.{value_module.from_number(1)}), "ERR_INVALID_ARG_TYPE");
    const bad = object.create_plain_object(rt);
    try node_shared.set_property(rt, bad, "before", text(rt, "no"));
    try expect_code(rt, call_method(rt, hooks, "createHook", &.{bad}), "ERR_INVALID_ARG_TYPE");
    _ = try function.call(rt, try call_method(rt, hooks, "createHook", &.{}), undefined_value, &.{});
}

test "GCProfiler records the collections between start and stop" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const profiler_class = modules.export_of("node:v8", "GCProfiler");
    const profiler = try function.construct(rt, profiler_class, &.{}, profiler_class);
    try testing.expectEqual(undefined_value, try call_method(rt, profiler, "stop", &.{}));
    _ = try call_method(rt, profiler, "start", &.{});
    _ = try call_method(rt, profiler, "start", &.{});
    gc.collect_garbage(rt);
    const data = try call_method(rt, profiler, "stop", &.{});
    try testing.expect(value_module.is_object(data));
    const statistics = try get(rt, data, "statistics");
    try testing.expect(try number_of(rt, statistics, "length") >= 1);
    const first = try get(rt, statistics, "0");
    try testing.expect(value_module.is_object(try get(rt, first, "beforeGC")));
    try testing.expect(try number_of(rt, data, "endTime") >= try number_of(rt, data, "startTime"));
    // [Symbol.dispose] stops a running profiler.
    _ = try call_method(rt, profiler, "start", &.{});
    const symbol_class = test_runtime.lookup(rt, "Symbol");
    const dispose = try get(rt, symbol_class, "dispose");
    const dispose_method = try object.get_property(rt, profiler, dispose);
    _ = try function.call(rt, dispose_method, profiler, &.{});
    // A method called on an object the class did not make throws reading #profiler.
    const outcome = test_runtime.outcome_of(rt, function.call(rt, try get(rt, profiler, "start"), object.create_plain_object(rt), &.{}));
    try testing.expect(outcome == .thrown);
}

test "startupSnapshot is not building a snapshot, and its setters throw ERR_NOT_BUILDING_SNAPSHOT" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const snapshot = modules.export_of("node:v8", "startupSnapshot");
    try testing.expectEqual(value_module.from_number(0), try call_method(rt, snapshot, "isBuildingSnapshot", &.{}));
    for ([_][]const u8{ "addSerializeCallback", "addDeserializeCallback", "setDeserializeMainFunction" }) |name| {
        try expect_code(rt, call_method(rt, snapshot, name, &.{undefined_value}), "ERR_NOT_BUILDING_SNAPSHOT");
    }
}

test "writeHeapSnapshot writes the heap's nodes and edges as a V8 heap snapshot file" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    var temporary = testing.tmpDir(.{});
    defer temporary.cleanup();
    var path_buffer: [256]u8 = undefined;
    const path = try std.fmt.bufPrint(&path_buffer, ".zig-cache/tmp/{s}/t.heapsnapshot", .{temporary.sub_path});
    const write = modules.export_of("node:v8", "writeHeapSnapshot");
    // Values of each kind the snapshot names, kept alive by an array.
    const keep = try function.call(rt, test_runtime.lookup(rt, "Array"), undefined_value, &.{
        text(rt, "a string"),
        try function.call(rt, test_runtime.lookup(rt, "Symbol"), undefined_value, &.{text(rt, "s")}),
        try function.call(rt, test_runtime.lookup(rt, "BigInt"), undefined_value, &.{value_module.from_number(5)}),
        object.create_plain_object(rt),
    });
    const global = test_runtime.lookup(rt, "globalThis");
    try node_shared.set_property(rt, global, "__snapshotValues", keep);
    const written = try function.call(rt, write, undefined_value, &.{text(rt, path)});
    try testing.expect(string.equals_latin1(rt, written, path));
    const fs = modules.export_of("node:fs", "default");
    const contents = try call_method(rt, fs, "readFileSync", &.{ text(rt, path), text(rt, "utf8") });
    const json = try get(rt, test_runtime.lookup(rt, "JSON"), "parse");
    const parsed = try function.call(rt, json, undefined_value, &.{contents});
    try testing.expect(try number_of(rt, try get(rt, parsed, "nodes"), "length") > 0);
    try expect_code(rt, function.call(rt, write, undefined_value, &.{ text(rt, path), value_module.from_number(1) }), "ERR_INVALID_ARG_TYPE");
    const bad = object.create_plain_object(rt);
    try node_shared.set_property(rt, bad, "exposeInternals", text(rt, "yes"));
    try expect_code(rt, function.call(rt, write, undefined_value, &.{ text(rt, path), bad }), "ERR_INVALID_ARG_TYPE");
    // getHeapSnapshot gives a stream of the same JSON.
    const stream = try function.call(rt, modules.export_of("node:v8", "getHeapSnapshot"), undefined_value, &.{});
    const chunk = try call_method(rt, stream, "read", &.{});
    _ = chunk;
    try testing.expectEqual(event_loop.Outcome.completed, event_loop.drain_microtasks(rt));
    _ = try call_method(rt, stream, "destroy", &.{});
    try testing.expectEqual(event_loop.Outcome.completed, event_loop.drain_microtasks(rt));
}
