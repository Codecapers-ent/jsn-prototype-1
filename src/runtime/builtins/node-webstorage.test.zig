//
// Tests node-webstorage.zig: the Storage class and its methods, the internal methods of a
// Storage that object.zig calls, the key order and quota, and the sessionStorage and
// localStorage globals.
//

const std = @import("std");
const define = @import("define.zig");
const function = @import("../function.zig");
const node_modules_test = @import("node-modules.test.zig");
const node_shared = @import("node-shared.zig");
const node_webstorage = @import("node-webstorage.zig");
const object = @import("../object.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const Runtime = runtime_state.Runtime;
const Value = value_module.Value;
const undefined_value = value_module.undefined_value;
const null_value = value_module.null_value;

fn text(rt: *Runtime, bytes: []const u8) Value {
    return string.string_from_latin1(rt, bytes);
}

fn key(rt: *Runtime, name: []const u8) Value {
    return define.key_of(rt, name);
}

fn get(rt: *Runtime, target: Value, name: []const u8) !Value {
    return object.get_property(rt, target, key(rt, name));
}

fn expect_text(rt: *Runtime, value: Value, expected: []const u8) !void {
    try testing.expect(value_module.is_string(value));
    try testing.expect(string.equals_latin1(rt, value, expected));
}

fn call_method(rt: *Runtime, target: Value, name: []const u8, arguments: []const Value) !Value {
    return node_shared.call_method(rt, target, name, arguments);
}

fn thrown_by(rt: *Runtime, result: runtime_state.Thrown!Value) !Value {
    const outcome = test_runtime.outcome_of(rt, result);
    try testing.expect(outcome == .thrown);
    return outcome.thrown;
}

fn expect_keys(rt: *Runtime, storage: Value, expected: []const []const u8) !void {
    const list = try object.own_property_keys(rt, storage);
    const keys = object.keys_of(list);
    try testing.expectEqual(expected.len, keys.len);
    for (keys, expected) |held, name| {
        const name_text = try @import("../conversions.zig").to_string(rt, held);
        try expect_text(rt, name_text, name);
    }
}

test "sessionStorage holds items behind Storage's methods" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const storage_class = modules.export_of("node:internal/globals/webstorage", "Storage");
    try testing.expectEqual(storage_class, try node_shared.read_global(rt, "Storage"));
    const session = try node_shared.read_global(rt, "sessionStorage");
    try testing.expect(node_webstorage.is_storage(session));
    try testing.expectEqual(session, try node_shared.read_global(rt, "sessionStorage"));

    // setItem converts the key and value to strings; getItem and key read them back in the
    // key index's order, and length counts them.
    _ = try call_method(rt, session, "setItem", &.{ text(rt, "b"), value_module.from_number(1) });
    _ = try call_method(rt, session, "setItem", &.{ text(rt, "a"), text(rt, "x") });
    _ = try call_method(rt, session, "setItem", &.{ text(rt, "a"), text(rt, "y") });
    try expect_text(rt, try call_method(rt, session, "getItem", &.{text(rt, "b")}), "1");
    try testing.expectEqual(null_value, try call_method(rt, session, "getItem", &.{text(rt, "none")}));
    try expect_text(rt, try call_method(rt, session, "key", &.{value_module.from_number(0)}), "a");
    try expect_text(rt, try call_method(rt, session, "key", &.{value_module.from_number(1.5)}), "b");
    try testing.expectEqual(null_value, try call_method(rt, session, "key", &.{value_module.from_number(-1)}));
    try testing.expectEqual(null_value, try call_method(rt, session, "key", &.{value_module.from_number(7)}));
    try testing.expectEqual(value_module.from_number(2), try get(rt, session, "length"));
    _ = try call_method(rt, session, "removeItem", &.{text(rt, "b")});
    _ = try call_method(rt, session, "removeItem", &.{text(rt, "b")});
    try testing.expectEqual(value_module.from_number(1), try get(rt, session, "length"));
    _ = try call_method(rt, session, "clear", &.{});
    try testing.expectEqual(value_module.from_number(0), try get(rt, session, "length"));

    // Too few arguments throw node's ERR_MISSING_ARGS, another `this` V8's Illegal
    // invocation, and the constructor without the module's key ERR_ILLEGAL_CONSTRUCTOR.
    const names = [_][]const u8{ "getItem", "key", "removeItem", "setItem" };
    for (names) |name| {
        const missing = try thrown_by(rt, call_method(rt, session, name, &.{}));
        try expect_text(rt, try get(rt, missing, "code"), "ERR_MISSING_ARGS");
    }
    const prototype = try get(rt, storage_class, "prototype");
    const all = [_][]const u8{ "clear", "getItem", "key", "removeItem", "setItem" };
    for (all) |name| {
        const method = try get(rt, prototype, name);
        const wrong = try thrown_by(rt, function.call(rt, method, value_module.from_number(1), &.{}));
        try expect_text(rt, try get(rt, wrong, "message"), "Illegal invocation");
    }
    const wrong_length = try thrown_by(rt, get(rt, prototype, "length"));
    try expect_text(rt, try get(rt, wrong_length, "message"), "Illegal invocation");
    const illegal = try thrown_by(rt, function.construct(rt, storage_class, &.{}, storage_class));
    try expect_text(rt, try get(rt, illegal, "code"), "ERR_ILLEGAL_CONSTRUCTOR");
    try expect_text(rt, try get(rt, illegal, "message"), "Illegal constructor");

    // The prototype's constructor comes after its methods, as node's template puts it.
    const own = try object.own_property_keys(rt, prototype);
    const last = object.keys_of(own)[object.keys_of(own).len - 1];
    try testing.expectEqual(runtime_state.name_value(rt, .constructor), last);
}

test "a Storage's internal methods answer as node's interceptors do" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const session = try node_shared.read_global(rt, "sessionStorage");

    // Assigning stores an item, even under a name the prototype has; reading a name the
    // prototype has reads the prototype's property, and a missing item reads undefined.
    try object.set_property(rt, session, key(rt, "b"), value_module.from_number(1));
    try object.set_property(rt, session, key(rt, "getItem"), text(rt, "shadow"));
    try object.set_property(rt, session, object.index_key(1), text(rt, "one"));
    try object.set_property(rt, session, key(rt, "~"), text(rt, "high"));
    try expect_text(rt, try get(rt, session, "b"), "1");
    try expect_text(rt, try object.get_property(rt, session, object.index_key(1)), "one");
    try testing.expect(object.is_callable(try get(rt, session, "getItem")));
    try testing.expectEqual(undefined_value, try get(rt, session, "missing"));
    try testing.expectEqual(value_module.from_number(4), try get(rt, session, "length"));
    try expect_keys(rt, session, &.{ "1", "b", "getItem", "~" });

    // [[GetOwnProperty]] and [[HasProperty]] find items but not the prototype's names.
    var descriptor: object.PropertyDescriptor = .{};
    try testing.expect(try object.get_own_property(rt, session, key(rt, "b"), &descriptor));
    try expect_text(rt, descriptor.value, "1");
    try testing.expect(!try object.get_own_property(rt, session, key(rt, "getItem"), &descriptor));
    try testing.expect(!try object.get_own_property(rt, session, key(rt, "missing"), &descriptor));
    try testing.expect(try object.has_property(rt, session, key(rt, "b")));
    try testing.expect(try object.has_property(rt, session, key(rt, "getItem")));
    try testing.expect(!try object.has_property(rt, session, key(rt, "missing")));

    // A symbol key is kept apart: present to `in` and getOwnPropertyDescriptor even before
    // it is set, as V8 answers, and never an item.
    const symbol = runtime_state.well_known_symbol(rt, .iterator);
    try testing.expect(try object.has_property(rt, session, symbol));
    try testing.expectEqual(undefined_value, try object.get_property(rt, session, symbol));
    try object.set_property(rt, session, symbol, value_module.from_number(7));
    try testing.expectEqual(value_module.from_number(7), try object.get_property(rt, session, symbol));
    try testing.expect(try object.delete(rt, session, symbol));
    try testing.expectEqual(undefined_value, try object.get_property(rt, session, symbol));
    try testing.expectEqual(value_module.from_number(4), try get(rt, session, "length"));

    // Defining with a value stores it; an accessor descriptor changes nothing.
    const value_descriptor = object.data_descriptor(text(rt, "9"), 0);
    try testing.expect(try object.define_own_property(rt, session, key(rt, "def"), &value_descriptor));
    try expect_text(rt, try get(rt, session, "def"), "9");
    var accessor: object.PropertyDescriptor = .{ .fields = object.descriptor_field.has_get };
    accessor.getter = undefined_value;
    try testing.expect(try object.define_own_property(rt, session, key(rt, "acc"), &accessor));
    try testing.expectEqual(undefined_value, try get(rt, session, "acc"));

    // Deleting removes the item; the Storage cannot be made non-extensible.
    try testing.expect(try object.delete(rt, session, key(rt, "def")));
    try testing.expect(try object.delete(rt, session, key(rt, "nothing")));
    try testing.expectEqual(undefined_value, try get(rt, session, "def"));
    try testing.expect(!try object.prevent_extensions(rt, session));

    // An object inheriting from the Storage reads its items, and assigning to it defines
    // its own property; past a Storage with no prototype it defines one too.
    const child = object.create_object(rt, session);
    try expect_text(rt, try get(rt, child, "b"), "1");
    try object.set_property(rt, child, key(rt, "c"), value_module.from_number(3));
    try testing.expectEqual(undefined_value, try get(rt, session, "c"));
    var own: object.PropertyDescriptor = .{};
    try testing.expect(try object.get_own_property(rt, child, key(rt, "c"), &own));
    const prototype = try object.get_prototype_of(rt, session);
    try testing.expect(try object.set_prototype_of(rt, session, null_value));
    try testing.expect(try object.has_property(rt, session, key(rt, "getItem")));
    try object.set_property(rt, child, key(rt, "d"), value_module.from_number(4));
    try testing.expect(try object.get_own_property(rt, child, key(rt, "d"), &own));
    try testing.expect(try object.set_prototype_of(rt, session, prototype));
}

test "keys sort by their UTF-16LE bytes and the quota stops a store" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    try testing.expectEqual(std.math.Order.lt, node_webstorage.compare_keys(rt, text(rt, "a"), text(rt, "b")));
    try testing.expectEqual(std.math.Order.lt, node_webstorage.compare_keys(rt, text(rt, "a"), text(rt, "ab")));
    try testing.expectEqual(std.math.Order.eq, node_webstorage.compare_keys(rt, text(rt, "ab"), text(rt, "ab")));
    const macron = string.string_from_wtf8(rt, "\xc4\x80");
    const latin = string.string_from_wtf8(rt, "\xc4\x81");
    try testing.expectEqual(std.math.Order.lt, node_webstorage.compare_keys(rt, macron, text(rt, "a")));
    try testing.expectEqual(std.math.Order.lt, node_webstorage.compare_keys(rt, macron, latin));
    const wide = string.string_from_wtf8(rt, "\xc5\x80");
    try testing.expectEqual(std.math.Order.gt, node_webstorage.compare_keys(rt, wide, macron));
    // U+0141 and "A" share their low byte, so the high byte decides.
    const stroke = string.string_from_wtf8(rt, "\xc5\x81");
    try testing.expectEqual(std.math.Order.gt, node_webstorage.compare_keys(rt, stroke, text(rt, "A")));

    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const session = try node_shared.read_global(rt, "sessionStorage");
    const repeat = try node_shared.property(rt, text(rt, "x"), "repeat");
    const big = try function.call(rt, repeat, text(rt, "x"), &.{value_module.from_number(5 * 1024 * 1024)});
    const quota = try thrown_by(rt, call_method(rt, session, "setItem", &.{ text(rt, "big"), big }));
    try expect_text(rt, try get(rt, quota, "name"), "QuotaExceededError");
    try expect_text(rt, try get(rt, quota, "message"), "Setting the value exceeded the quota");
    try testing.expectEqual(value_module.from_number(0), try get(rt, session, "length"));
    const fits = try function.call(rt, repeat, text(rt, "x"), &.{value_module.from_number(5 * 1024 * 1024 - 20)});
    _ = try call_method(rt, session, "setItem", &.{ text(rt, "big"), fits });
    _ = try call_method(rt, session, "setItem", &.{ text(rt, "big"), text(rt, "small") });
    _ = try call_method(rt, session, "setItem", &.{ text(rt, "other"), fits });
    _ = try thrown_by(rt, call_method(rt, session, "setItem", &.{ text(rt, "big"), fits }));
    try expect_text(rt, try call_method(rt, session, "getItem", &.{text(rt, "big")}), "small");
}

test "the sessionStorage and localStorage globals can be replaced" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const global = runtime_state.intrinsic(rt, .global_object);
    try testing.expectEqual(undefined_value, try get(rt, global, "localStorage"));
    try testing.expectEqual(undefined_value, try get(rt, global, "localStorage"));
    try object.set_property(rt, global, key(rt, "localStorage"), value_module.from_number(5));
    try testing.expectEqual(value_module.from_number(5), try get(rt, global, "localStorage"));
    try object.set_property(rt, global, key(rt, "sessionStorage"), value_module.from_number(6));
    try testing.expectEqual(value_module.from_number(6), try get(rt, global, "sessionStorage"));
}
