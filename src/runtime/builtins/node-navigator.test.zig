//
// Tests node-navigator.zig: the Navigator getters and their private-field checks, the Lock
// and LockManager classes, request's checks, and the lock queue: exclusive and shared
// grants, ifAvailable misses, stealing, AbortSignal requests, query and the diagnostics
// channels.
//

const std = @import("std");
const define = @import("define.zig");
const function = @import("../function.zig");
const node_modules_test = @import("node-modules.test.zig");
const node_navigator = @import("node-navigator.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const promise = @import("../promise.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const null_value = value_module.null_value;
const undefined_value = value_module.undefined_value;
const object_layout = @import("../object-layout.zig");
const rejected = object_layout.promise_state.rejected;
const fulfilled = object_layout.promise_state.fulfilled;
const pending = object_layout.promise_state.pending;

const navigator_path = "node:internal/globals/navigator";

fn text(rt: *Runtime, bytes: []const u8) Value {
    return string.string_from_latin1(rt, bytes);
}

fn get(rt: *Runtime, target: Value, name: []const u8) !Value {
    return object.get_property(rt, target, define.key_of(rt, name));
}

fn set(rt: *Runtime, target: Value, name: []const u8, value: Value) !void {
    try object.set_property(rt, target, define.key_of(rt, name), value);
}

fn options(rt: *Runtime, name: []const u8, value: Value) !Value {
    const made = object.create_plain_object(rt);
    try set(rt, made, name, value);
    return made;
}

fn expect_text(rt: *Runtime, value: Value, expected: []const u8) !void {
    try testing.expect(value_module.is_string(value));
    try testing.expect(string.equals_latin1(rt, value, expected));
}

fn getter(rt: *Runtime, prototype: Value, name: []const u8) !Value {
    var descriptor: object.PropertyDescriptor = .{};
    const found = try object.get_own_property(rt, prototype, define.key_of(rt, name), &descriptor);
    try testing.expect(found);
    return descriptor.getter;
}

fn state_of_promise(value: Value) u64 {
    return promise.promise_of(value).state;
}

fn result_of_promise(value: Value) Value {
    return promise.promise_of(value).result;
}

fn drain(rt: *Runtime) !void {
    try testing.expectEqual(@as(?Value, null), promise.run_jobs(rt));
}

fn thrown(rt: *Runtime, result: Thrown!Value) bool {
    return test_runtime.outcome_of(rt, result) == .thrown;
}

//
// A callback that records the lock it gets in the list in its first slot and returns the
// value in its second slot.
//
fn recording_callback(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const slots = define.slots_of(call.callee);
    _ = try node_shared.array_push(rt, slots[0], define.argument(call, 0));
    return slots[1];
}

fn make_callback(rt: *Runtime, list: Value, result: Value) Value {
    const made = define.create_function(rt, recording_callback, text(rt, "callback"), 1);
    define.slots_of(made)[0] = list;
    define.slots_of(made)[1] = result;
    return made;
}

fn throwing_callback(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = call;
    return runtime_state.throw_value(rt, text(rt, "thrown"));
}

fn request(rt: *Runtime, locks: Value, arguments: []const Value) !Value {
    const method = try get(rt, locks, "request");
    const made = try function.call(rt, method, locks, arguments);
    try testing.expect(promise.is_promise(made));
    return made;
}

fn expect_rejected_with_name(rt: *Runtime, value: Value, name: []const u8) !void {
    try testing.expectEqual(rejected, state_of_promise(value));
    try expect_text(rt, try get(rt, result_of_promise(value), "name"), name);
}

fn expect_fulfilled_with(rt: *Runtime, value: Value, expected: []const u8) !void {
    try testing.expectEqual(fulfilled, state_of_promise(value));
    try expect_text(rt, result_of_promise(value), expected);
}

test "the navigator global gives node's values, and the getters check their receiver" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const navigator = modules.export_of(navigator_path, "navigator");
    const class = modules.export_of(navigator_path, "Navigator");
    const global = runtime_state.intrinsic(rt, .global_object);
    try testing.expectEqual(navigator, try get(rt, global, "navigator"));
    try testing.expectEqual(class, try get(rt, global, "Navigator"));
    try expect_text(rt, try get(rt, navigator, "language"), "en-US");
    try expect_text(rt, try get(rt, navigator, "userAgent"), "Node.js/26");
    try testing.expect(value_module.is_string(try get(rt, navigator, "platform")));
    const count = try get(rt, navigator, "hardwareConcurrency");
    try testing.expect(value_module.is_number(count));
    try testing.expectEqual(count, try get(rt, navigator, "hardwareConcurrency"));
    const languages = try get(rt, navigator, "languages");
    try testing.expectEqual(languages, try get(rt, navigator, "languages"));
    try expect_text(rt, try node_shared.array_at(rt, languages, 0), "en-US");
    const locks = try get(rt, navigator, "locks");
    try testing.expectEqual(locks, try get(rt, navigator, "locks"));
    try testing.expectEqual(modules.export_of(navigator_path, "locks"), locks);

    const prototype = try get(rt, class, "prototype");
    const plain = object.create_plain_object(rt);
    const names = [_][]const u8{ "hardwareConcurrency", "locks", "language", "languages", "userAgent", "platform" };
    for (names) |name| {
        const read = try getter(rt, prototype, name);
        try testing.expect(thrown(rt, function.call(rt, read, plain, &.{})));
        try testing.expect(thrown(rt, function.call(rt, read, undefined_value, &.{})));
    }
    try testing.expect(thrown(rt, function.construct(rt, class, &.{}, class)));
    try testing.expect(thrown(rt, function.call(rt, class, undefined_value, &.{})));

    try testing.expect(std.mem.eql(u8, "MacIntel", node_navigator.navigator_platform(.macos, .aarch64)));
    try testing.expect(std.mem.eql(u8, "Win32", node_navigator.navigator_platform(.windows, .x86_64)));
    try testing.expect(std.mem.eql(u8, "Linux x86_64", node_navigator.navigator_platform(.linux, .x86_64)));
    try testing.expect(std.mem.eql(u8, "Linux i686", node_navigator.navigator_platform(.linux, .x86)));
    try testing.expect(std.mem.eql(u8, "Linux arm64", node_navigator.navigator_platform(.linux, .aarch64)));
    try testing.expect(std.mem.eql(u8, "Linux", node_navigator.navigator_platform(.linux, .riscv64)));
}

test "Lock and LockManager are made only by the module, and their members check this" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const lock_class = modules.export_of(navigator_path, "Lock");
    const manager_class = modules.export_of(navigator_path, "LockManager");
    const locks = modules.export_of(navigator_path, "locks");
    try testing.expect(thrown(rt, function.construct(rt, lock_class, &.{}, lock_class)));
    try testing.expect(thrown(rt, function.call(rt, lock_class, undefined_value, &.{})));
    try testing.expect(thrown(rt, function.construct(rt, manager_class, &.{}, manager_class)));
    try testing.expect(thrown(rt, function.call(rt, manager_class, undefined_value, &.{})));
    const lock_prototype = try get(rt, lock_class, "prototype");
    const plain = object.create_plain_object(rt);
    try testing.expect(thrown(rt, function.call(rt, try getter(rt, lock_prototype, "name"), plain, &.{})));
    try testing.expect(thrown(rt, function.call(rt, try getter(rt, lock_prototype, "mode"), plain, &.{})));
    const fake = object.create_object(rt, lock_prototype);
    try testing.expectEqual(undefined_value, try get(rt, fake, "name"));

    const query = try get(rt, locks, "query");
    const refused = try function.call(rt, query, plain, &.{});
    try testing.expectEqual(rejected, state_of_promise(refused));
    const answered = try function.call(rt, query, locks, &.{});
    try testing.expectEqual(pending, state_of_promise(answered));
    try drain(rt);
    const snapshot = result_of_promise(answered);
    try testing.expectEqual(@as(u64, 0), try node_shared.array_length(rt, try get(rt, snapshot, "held")));
    try testing.expectEqual(@as(u64, 0), try node_shared.array_length(rt, try get(rt, snapshot, "pending")));
}

test "request checks its arguments in node's order and rejects with node's errors" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const locks = modules.export_of(navigator_path, "locks");
    const granted = node_shared.make_array(rt);
    const callback = make_callback(rt, granted, text(rt, "done"));
    const no_callback = try request(rt, locks, &.{text(rt, "a")});
    try expect_rejected_with_name(rt, no_callback, "TypeError");
    const hyphen = try request(rt, locks, &.{ text(rt, "-a"), callback });
    try expect_rejected_with_name(rt, hyphen, "NotSupportedError");
    const steal_and_available = object.create_plain_object(rt);
    try set(rt, steal_and_available, "steal", value_module.true_value);
    try set(rt, steal_and_available, "ifAvailable", value_module.true_value);
    try expect_rejected_with_name(rt, try request(rt, locks, &.{ text(rt, "a"), steal_and_available, callback }), "NotSupportedError");
    const shared_steal = try options(rt, "mode", text(rt, "shared"));
    try set(rt, shared_steal, "steal", value_module.true_value);
    try expect_rejected_with_name(rt, try request(rt, locks, &.{ text(rt, "a"), shared_steal, callback }), "NotSupportedError");
    const bad_mode = try options(rt, "mode", text(rt, "other"));
    try expect_rejected_with_name(rt, try request(rt, locks, &.{ text(rt, "a"), bad_mode, callback }), "TypeError");
    const symbol_constructor = try node_shared.read_global(rt, "Symbol");
    const symbol = try function.call(rt, symbol_constructor, undefined_value, &.{});
    const symbol_mode = try options(rt, "mode", symbol);
    try expect_rejected_with_name(rt, try request(rt, locks, &.{ text(rt, "a"), symbol_mode, callback }), "TypeError");
    try expect_rejected_with_name(rt, try request(rt, locks, &.{ symbol, callback }), "TypeError");
    const number = value_module.from_number(5);
    try expect_rejected_with_name(rt, try request(rt, locks, &.{ text(rt, "a"), number, callback }), "TypeError");
    const bad_signal = try options(rt, "signal", number);
    try expect_rejected_with_name(rt, try request(rt, locks, &.{ text(rt, "a"), bad_signal, callback }), "TypeError");
    const object_signal = try options(rt, "signal", object.create_plain_object(rt));
    try expect_rejected_with_name(rt, try request(rt, locks, &.{ text(rt, "a"), object_signal, callback }), "TypeError");
    const abort_signal = modules.export_of("node:internal/globals/abort", "AbortSignal");
    const aborted = try function.call(rt, try get(rt, abort_signal, "abort"), abort_signal, &.{});
    const aborted_options = try options(rt, "signal", aborted);
    try expect_rejected_with_name(rt, try request(rt, locks, &.{ text(rt, "a"), aborted_options, callback }), "AbortError");
    const controller_class = modules.export_of("node:internal/globals/abort", "AbortController");
    const controller = try function.construct(rt, controller_class, &.{}, controller_class);
    const signal_steal = try options(rt, "signal", try get(rt, controller, "signal"));
    try set(rt, signal_steal, "steal", value_module.true_value);
    try expect_rejected_with_name(rt, try request(rt, locks, &.{ text(rt, "a"), signal_steal, callback }), "NotSupportedError");
    try testing.expectEqual(@as(u64, 0), try node_shared.array_length(rt, granted));

    const with_null = try request(rt, locks, &.{ text(rt, "a"), null_value, callback });
    try testing.expectEqual(@as(u64, 1), try node_shared.array_length(rt, granted));
    try drain(rt);
    try expect_fulfilled_with(rt, with_null, "done");
    const with_function = try request(rt, locks, &.{ value_module.from_number(7), callback, callback });
    try drain(rt);
    try expect_fulfilled_with(rt, with_function, "done");
    const lock = try node_shared.array_at(rt, granted, 1);
    try expect_text(rt, try get(rt, lock, "name"), "7");
    try expect_text(rt, try get(rt, lock, "mode"), "exclusive");
}

test "the queue grants exclusive and shared locks in order, misses, steals and reports" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const locks = modules.export_of(navigator_path, "locks");
    const messages = node_shared.make_array(rt);
    const subscribe = modules.export_of("node:diagnostics_channel", "subscribe");
    const names = [_][]const u8{ "locks.request.start", "locks.request.grant", "locks.request.miss", "locks.request.end" };
    for (names) |name| {
        _ = try function.call(rt, subscribe, undefined_value, &.{ text(rt, name), make_callback(rt, messages, undefined_value) });
    }
    const granted = node_shared.make_array(rt);
    const first_hold = promise.create_intrinsic_promise(rt);
    const first = try request(rt, locks, &.{ text(rt, "r"), make_callback(rt, granted, first_hold) });
    const second = try request(rt, locks, &.{ text(rt, "r"), make_callback(rt, granted, text(rt, "second")) });
    const missed = try request(rt, locks, &.{ text(rt, "r"), try options(rt, "ifAvailable", value_module.true_value), make_callback(rt, granted, text(rt, "missed")) });
    const missed_hold = promise.create_intrinsic_promise(rt);
    const missed_later = try request(rt, locks, &.{ text(rt, "r"), try options(rt, "ifAvailable", value_module.true_value), make_callback(rt, granted, missed_hold) });
    const missed_failing = promise.create_intrinsic_promise(rt);
    const missed_rejects = try request(rt, locks, &.{ text(rt, "r"), try options(rt, "ifAvailable", value_module.true_value), make_callback(rt, granted, missed_failing) });
    const throwing = define.create_function(rt, throwing_callback, text(rt, "throwing"), 1);
    const missed_throws = try request(rt, locks, &.{ text(rt, "r"), try options(rt, "ifAvailable", value_module.true_value), throwing });
    const shared_hold = promise.create_intrinsic_promise(rt);
    const shared_one = try request(rt, locks, &.{ text(rt, "s"), try options(rt, "mode", text(rt, "shared")), make_callback(rt, granted, shared_hold) });
    const shared_two = try request(rt, locks, &.{ text(rt, "s"), try options(rt, "mode", text(rt, "shared")), make_callback(rt, granted, text(rt, "two")) });
    try testing.expectEqual(@as(u64, 6), try node_shared.array_length(rt, granted));
    try testing.expectEqual(null_value, try node_shared.array_at(rt, granted, 1));

    const query = try get(rt, locks, "query");
    const answered = try function.call(rt, query, locks, &.{});
    try drain(rt);
    const snapshot = result_of_promise(answered);
    try testing.expectEqual(@as(u64, 2), try node_shared.array_length(rt, try get(rt, snapshot, "held")));
    const waiting = try get(rt, snapshot, "pending");
    try testing.expectEqual(@as(u64, 1), try node_shared.array_length(rt, waiting));
    const info = try node_shared.array_at(rt, waiting, 0);
    try expect_text(rt, try get(rt, info, "name"), "r");
    try testing.expect(value_module.is_string(try get(rt, info, "clientId")));

    try expect_fulfilled_with(rt, missed, "missed");
    try expect_fulfilled_with(rt, shared_two, "two");
    try testing.expectEqual(rejected, state_of_promise(missed_throws));
    promise.resolve_promise(rt, missed_hold, text(rt, "later"));
    promise.reject_promise(rt, missed_failing, text(rt, "failed"));
    promise.resolve_promise(rt, shared_hold, text(rt, "one"));
    promise.resolve_promise(rt, first_hold, text(rt, "first"));
    try drain(rt);
    try expect_fulfilled_with(rt, missed_later, "later");
    try testing.expectEqual(rejected, state_of_promise(missed_rejects));
    try expect_fulfilled_with(rt, shared_one, "one");
    try expect_fulfilled_with(rt, first, "first");
    try expect_fulfilled_with(rt, second, "second");
    try testing.expect(try node_shared.array_length(rt, messages) > 10);

    const forever = promise.create_intrinsic_promise(rt);
    const held = try request(rt, locks, &.{ text(rt, "t"), make_callback(rt, granted, forever) });
    const stealer = try request(rt, locks, &.{ text(rt, "t"), try options(rt, "steal", value_module.true_value), make_callback(rt, granted, text(rt, "stole")) });
    try drain(rt);
    try expect_rejected_with_name(rt, held, "AbortError");
    try expect_fulfilled_with(rt, stealer, "stole");
    promise.resolve_promise(rt, forever, text(rt, "too late"));
    try drain(rt);

    const failing_hold = promise.create_intrinsic_promise(rt);
    const failing = try request(rt, locks, &.{ text(rt, "f"), make_callback(rt, granted, failing_hold) });
    promise.reject_promise(rt, failing_hold, text(rt, "LOCK_STOLEN"));
    try drain(rt);
    try testing.expectEqual(rejected, state_of_promise(failing));
    const sync_throw = try request(rt, locks, &.{ text(rt, "g"), throwing });
    try drain(rt);
    try testing.expectEqual(rejected, state_of_promise(sync_throw));
    const after = try request(rt, locks, &.{ text(rt, "g"), try options(rt, "ifAvailable", value_module.true_value), make_callback(rt, granted, text(rt, "after")) });
    try drain(rt);
    try expect_fulfilled_with(rt, after, "after");
    const last = try node_shared.array_length(rt, granted);
    try testing.expectEqual(null_value, try node_shared.array_at(rt, granted, last - 1));
}

test "a request with a signal is granted, or rejects when the signal aborts first" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const locks = modules.export_of(navigator_path, "locks");
    const messages = node_shared.make_array(rt);
    const subscribe = modules.export_of("node:diagnostics_channel", "subscribe");
    _ = try function.call(rt, subscribe, undefined_value, &.{ text(rt, "locks.request.end"), make_callback(rt, messages, undefined_value) });
    _ = try function.call(rt, subscribe, undefined_value, &.{ text(rt, "locks.request.grant"), make_callback(rt, messages, undefined_value) });
    const controller_class = modules.export_of("node:internal/globals/abort", "AbortController");
    const granted = node_shared.make_array(rt);
    const blocker_hold = promise.create_intrinsic_promise(rt);
    const blocker = try request(rt, locks, &.{ text(rt, "b"), make_callback(rt, granted, blocker_hold) });

    const quiet = try function.construct(rt, controller_class, &.{}, controller_class);
    const quiet_options = try options(rt, "signal", try get(rt, quiet, "signal"));
    const waits = try request(rt, locks, &.{ text(rt, "b"), quiet_options, make_callback(rt, granted, text(rt, "waited")) });
    const loud = try function.construct(rt, controller_class, &.{}, controller_class);
    const loud_options = try options(rt, "signal", try get(rt, loud, "signal"));
    const gives_up = try request(rt, locks, &.{ text(rt, "b"), loud_options, make_callback(rt, granted, text(rt, "never")) });
    _ = try function.call(rt, try get(rt, loud, "abort"), loud, &.{});
    const reasoned = try function.construct(rt, controller_class, &.{}, controller_class);
    const reasoned_options = try options(rt, "signal", try get(rt, reasoned, "signal"));
    const with_reason = try request(rt, locks, &.{ text(rt, "b"), reasoned_options, make_callback(rt, granted, text(rt, "never")) });
    _ = try function.call(rt, try get(rt, reasoned, "abort"), reasoned, &.{value_module.false_value});
    try drain(rt);
    try expect_rejected_with_name(rt, gives_up, "AbortError");
    try expect_rejected_with_name(rt, with_reason, "AbortError");
    try testing.expectEqual(pending, state_of_promise(waits));

    promise.resolve_promise(rt, blocker_hold, text(rt, "blocked"));
    try drain(rt);
    try expect_fulfilled_with(rt, blocker, "blocked");
    try expect_fulfilled_with(rt, waits, "waited");
    try testing.expectEqual(@as(u64, 2), try node_shared.array_length(rt, granted));

    const holder_signal = try function.construct(rt, controller_class, &.{}, controller_class);
    const holder_options = try options(rt, "signal", try get(rt, holder_signal, "signal"));
    const forever = promise.create_intrinsic_promise(rt);
    const holder = try request(rt, locks, &.{ text(rt, "h"), holder_options, make_callback(rt, granted, forever) });
    try drain(rt);
    const stealer = try request(rt, locks, &.{ text(rt, "h"), try options(rt, "steal", value_module.true_value), make_callback(rt, granted, text(rt, "stole")) });
    try drain(rt);
    try expect_rejected_with_name(rt, holder, "AbortError");
    try expect_fulfilled_with(rt, stealer, "stole");
    try testing.expect(try node_shared.array_length(rt, messages) >= 4);
}
