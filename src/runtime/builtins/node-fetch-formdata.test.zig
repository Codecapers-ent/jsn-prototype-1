//
// Tests node-fetch-formdata.zig and the iterator mixin and inspect method of
// node-fetch-headers.zig through the NativeModules harness of node-modules.test.zig, which
// evaluates node:internal/globals/fetch with its real dependencies, so FormData holds real
// Blob and File values and util.inspect formats as a program's would.
//

const std = @import("std");
const define = @import("define.zig");
const formdata = @import("node-fetch-formdata.zig");
const function = @import("../function.zig");
const node_crypto = @import("node-crypto.zig");
const node_modules_test = @import("node-modules.test.zig");
const node_shared = @import("node-shared.zig");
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

fn property(rt: *Runtime, target: Value, name: []const u8) !Value {
    return object.get_property(rt, target, define.key_of(rt, name));
}

fn call(rt: *Runtime, target: Value, name: []const u8, arguments: []const Value) !Value {
    return function.call(rt, try property(rt, target, name), target, arguments);
}

fn expect_text(rt: *Runtime, value: Value, expected: []const u8) !void {
    if (!value_module.is_string(value) or !string.equals_latin1(rt, value, expected)) {
        return error.TestUnexpectedResult;
    }
}

//
// The thrown error's message, clearing the pending exception.
//
fn take_message(rt: *Runtime) !Value {
    const thrown = rt.pending_exception;
    rt.pending_exception = undefined_value;
    return property(rt, thrown, "message");
}

//
// Makes a Blob of the bytes with the type.
//
fn make_blob(rt: *Runtime, bytes: []const u8, kind: []const u8) !Value {
    const blob_class = try node_shared.read_global(rt, "Blob");
    const parts = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, parts, text(rt, bytes));
    const options = object.create_plain_object(rt);
    try node_shared.set_property(rt, options, "type", text(rt, kind));
    return function.construct(rt, blob_class, &.{ parts, options }, blob_class);
}

test "the boundary's number is below 1e11, so eleven digits hold it" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    var index: usize = 0;
    while (index < 64) : (index += 1) {
        try testing.expect(node_crypto.random_below(host.rt, 100_000_000_000) < 100_000_000_000);
    }
}

test "FormData keeps entries in order, turns Blobs into Files and replaces on set" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const class = try node_shared.read_global(rt, "FormData");
    try testing.expectEqual(class, modules.export_of("node:internal/globals/fetch", "FormData"));
    const form = try function.construct(rt, class, &.{}, class);
    _ = try call(rt, form, "append", &.{ text(rt, "a"), text(rt, "1") });
    _ = try call(rt, form, "append", &.{ text(rt, "b"), try make_blob(rt, "xy", "text/plain") });
    _ = try call(rt, form, "append", &.{ text(rt, "a"), text(rt, "2") });
    _ = try call(rt, form, "append", &.{ text(rt, "c"), try make_blob(rt, "z", ""), text(rt, "name.txt") });
    try expect_text(rt, try call(rt, form, "get", &.{text(rt, "a")}), "1");
    try testing.expectEqual(value_module.null_value, try call(rt, form, "get", &.{text(rt, "q")}));
    try testing.expectEqual(value_module.true_value, try call(rt, form, "has", &.{text(rt, "b")}));
    try testing.expectEqual(value_module.false_value, try call(rt, form, "has", &.{text(rt, "q")}));
    const all = try call(rt, form, "getAll", &.{text(rt, "a")});
    try testing.expectEqual(@as(u64, 2), try node_shared.array_length(rt, all));
    const blob_entry = try call(rt, form, "get", &.{text(rt, "b")});
    try expect_text(rt, try property(rt, blob_entry, "name"), "blob");
    try expect_text(rt, try property(rt, blob_entry, "type"), "text/plain");
    const named = try call(rt, form, "get", &.{text(rt, "c")});
    try expect_text(rt, try property(rt, named, "name"), "name.txt");

    // set replaces the first "a" and drops the second; a new name is appended.
    _ = try call(rt, form, "set", &.{ text(rt, "a"), text(rt, "3") });
    _ = try call(rt, form, "set", &.{ text(rt, "z"), text(rt, "new") });
    _ = try call(rt, form, "delete", &.{text(rt, "b")});
    const keys = try call(rt, form, "keys", &.{});
    const expected = [_][]const u8{ "a", "c", "z" };
    for (expected) |name| {
        const step = try call(rt, keys, "next", &.{});
        try expect_text(rt, try property(rt, step, "value"), name);
    }
    const last = try call(rt, keys, "next", &.{});
    try testing.expectEqual(value_module.true_value, try property(rt, last, "done"));
    try testing.expectEqual(value_module.true_value, try property(rt, try call(rt, keys, "next", &.{}), "done"));

    // entries and values give pairs and values; forEach visits each pair.
    const entries = try call(rt, form, "entries", &.{});
    const first = try property(rt, try call(rt, entries, "next", &.{}), "value");
    try expect_text(rt, try node_shared.array_at(rt, first, 0), "a");
    try expect_text(rt, try node_shared.array_at(rt, first, 1), "3");
    const values = try call(rt, form, "values", &.{});
    try expect_text(rt, try property(rt, try call(rt, values, "next", &.{}), "value"), "3");
    const counter = try node_shared.read_global(rt, "Array");
    const seen = try function.construct(rt, counter, &.{}, counter);
    const push = try property(rt, seen, "push");
    const bound = try call(rt, push, "bind", &.{seen});
    _ = try call(rt, form, "forEach", &.{bound});
    try testing.expectEqual(@as(u64, 9), try node_shared.array_length(rt, seen));

    // The boundary is made once.
    const state = define.slots_of(try property(rt, form, "append"))[0];
    const boundary = try formdata.get_boundary(rt, state, form);
    try testing.expectEqual(boundary, try formdata.get_boundary(rt, state, form));
    try testing.expectEqual(@as(u32, 32), string.length_of(boundary));
    try testing.expect(try formdata.is_form_data(rt, state, form));
    try formdata.set_state(rt, state, form, node_shared.make_array(rt));
    try testing.expectEqual(@as(u64, 0), try node_shared.array_length(rt, try formdata.get_state(rt, state, form)));
}

test "FormData's errors and util.inspect's view" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const class = try node_shared.read_global(rt, "FormData");
    try testing.expectError(error.Thrown, function.construct(rt, class, &.{value_module.from_number(1)}, class));
    try expect_text(rt, try take_message(rt), "FormData constructor: Argument 1 could not be converted to: undefined.");
    const form = try function.construct(rt, class, &.{}, class);
    try testing.expectError(error.Thrown, call(rt, form, "append", &.{text(rt, "a")}));
    try expect_text(rt, try take_message(rt), "FormData.append: 2 arguments required, but only 1 found.");
    try testing.expectError(error.Thrown, call(rt, form, "set", &.{ text(rt, "a"), text(rt, "b"), text(rt, "c") }));
    try expect_text(rt, try take_message(rt), "FormData.set: Expected value (\"\"b\"\") to be an instance of Blob.");
    try testing.expectError(error.Thrown, function.call(rt, try property(rt, form, "get"), object.create_plain_object(rt), &.{text(rt, "a")}));
    try expect_text(rt, try take_message(rt), "Illegal invocation");
    try testing.expectError(error.Thrown, call(rt, form, "forEach", &.{value_module.from_number(5)}));
    try expect_text(rt, try take_message(rt), "Failed to execute 'forEach' on 'FormData': parameter 1 is not of type 'Function'.");
    const headers_class = try node_shared.read_global(rt, "Headers");
    const headers = try function.construct(rt, headers_class, &.{}, headers_class);
    const iterator = try call(rt, form, "keys", &.{});
    try testing.expectError(error.Thrown, function.call(rt, try property(rt, iterator, "next"), try call(rt, headers, "keys", &.{}), &.{}));
    try expect_text(rt, try take_message(rt), "'next' called on an object that does not implement interface FormData Iterator.");

    _ = try call(rt, form, "append", &.{ text(rt, "x"), text(rt, "1") });
    _ = try call(rt, form, "append", &.{ text(rt, "x"), text(rt, "2") });
    _ = try call(rt, form, "append", &.{ text(rt, "y"), text(rt, "3") });
    _ = try call(rt, headers, "append", &.{ text(rt, "A"), text(rt, "1") });
    const inspect = modules.export_of("node:util", "inspect");
    const options = object.create_plain_object(rt);
    try node_shared.set_property(rt, options, "colors", value_module.false_value);
    try expect_text(rt, try function.call(rt, inspect, undefined_value, &.{ form, options }), "FormData { x: [ '1', '2' ], y: '3' }");
    try expect_text(rt, try function.call(rt, inspect, undefined_value, &.{headers}), "Headers { A: '1' }");
}
