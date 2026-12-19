//
// Tests node-module-hooks.zig: registerHooks' checks, the ModuleHooks objects it makes, their
// ids and the hook lists, and deregister and Symbol.dispose.
//

const std = @import("std");
const define = @import("define.zig");
const function = @import("../function.zig");
const node_modules_test = @import("node-modules.test.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const symbol = @import("../symbol.zig");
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

fn expect_message(rt: *Runtime, outcome: test_runtime.Outcome, expected: []const u8) !void {
    try testing.expect(outcome == .thrown);
    const message = try get(rt, outcome.thrown, "message");
    try testing.expect(string.equals_latin1(rt, message, expected));
}

fn list_length(rt: *Runtime, state: Value, name: []const u8) !u64 {
    return node_shared.array_length(rt, try node_shared.state_get(rt, state, name));
}

test "registerHooks makes frozen ModuleHooks that join and leave the hook lists" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const register = modules.export_of("node:module", "registerHooks");
    const class = modules.export_of("node:module", "default");
    try testing.expectEqual(register, try get(rt, class, "registerHooks"));
    const state = define.slots_of(register)[0];

    // undefined and null throw as destructuring them does, and a hook that is given but is
    // not a function throws ERR_INVALID_ARG_TYPE naming it.
    try expect_message(
        rt,
        test_runtime.outcome_of(rt, function.call(rt, register, undefined_value, &.{})),
        "Cannot destructure property 'resolve' of 'hooks' as it is undefined.",
    );
    try expect_message(
        rt,
        test_runtime.outcome_of(rt, function.call(rt, register, undefined_value, &.{value_module.null_value})),
        "Cannot destructure property 'resolve' of 'hooks' as it is null.",
    );
    const bad_resolve = object.create_plain_object(rt);
    try node_shared.set_property(rt, bad_resolve, "resolve", value_module.from_number(1));
    const resolve_outcome = test_runtime.outcome_of(rt, function.call(rt, register, undefined_value, &.{bad_resolve}));
    try testing.expect(resolve_outcome == .thrown);
    try testing.expect(string.equals_latin1(rt, try get(rt, resolve_outcome.thrown, "code"), "ERR_INVALID_ARG_TYPE"));
    const bad_load = object.create_plain_object(rt);
    try node_shared.set_property(rt, bad_load, "load", text(rt, "a"));
    const load_outcome = test_runtime.outcome_of(rt, function.call(rt, register, undefined_value, &.{bad_load}));
    try testing.expect(load_outcome == .thrown);

    // A hooks object with both hooks joins both lists; a primitive gives one with neither.
    const hook = try node_shared.read_global(rt, "String");
    const both = object.create_plain_object(rt);
    try node_shared.set_property(rt, both, "resolve", hook);
    try node_shared.set_property(rt, both, "load", hook);
    const first = try function.call(rt, register, undefined_value, &.{both});
    const second = try function.call(rt, register, undefined_value, &.{text(rt, "x")});
    try testing.expectEqual(@as(u64, 1), try list_length(rt, state, "resolveHooks"));
    try testing.expectEqual(@as(u64, 1), try list_length(rt, state, "loadHooks"));
    try testing.expectEqual(hook, try get(rt, first, "resolve"));
    try testing.expectEqual(undefined_value, try get(rt, second, "load"));
    try testing.expect(!try object.is_extensible(rt, first));
    const hook_id = try node_shared.state_get(rt, state, "hookId");
    const id = try object.get_property(rt, first, hook_id);
    try testing.expect(value_module.is_symbol(id));
    try testing.expect(string.equals_latin1(rt, symbol.description_of(id), "module-hook-0"));
    const prototype = try object.get_prototype_of(rt, first);
    const modules_class = try get(rt, prototype, "constructor");
    try testing.expect(string.equals_latin1(rt, try get(rt, modules_class, "name"), "ModuleHooks"));

    // deregister takes the hooks off both lists, Symbol.dispose is the same function, and
    // deregistering again or on hooks in no list changes nothing.
    const deregister = try get(rt, prototype, "deregister");
    const dispose = try object.get_property(rt, prototype, runtime_state.well_known_symbol(rt, .dispose));
    try testing.expectEqual(deregister, dispose);
    _ = try function.call(rt, deregister, first, &.{});
    try testing.expectEqual(@as(u64, 0), try list_length(rt, state, "resolveHooks"));
    try testing.expectEqual(@as(u64, 0), try list_length(rt, state, "loadHooks"));
    _ = try function.call(rt, dispose, second, &.{});
    _ = try function.call(rt, deregister, value_module.from_number(5), &.{});
    const on_null = test_runtime.outcome_of(rt, function.call(rt, deregister, value_module.null_value, &.{}));
    try testing.expect(on_null == .thrown);

    // Two registered hooks leave the list one at a time, the one whose id matches first.
    const third = try function.call(rt, register, undefined_value, &.{both});
    const fourth = try function.call(rt, register, undefined_value, &.{both});
    _ = try function.call(rt, deregister, fourth, &.{});
    try testing.expectEqual(@as(u64, 1), try list_length(rt, state, "resolveHooks"));
    try testing.expectEqual(third, try node_shared.array_at(rt, try node_shared.state_get(rt, state, "resolveHooks"), 0));

    // The class needs new, and new with a subclass prototype keeps it.
    const without_new = test_runtime.outcome_of(rt, function.call(rt, modules_class, undefined_value, &.{}));
    try test_runtime.expect_thrown(rt, without_new, "TypeError");
    const made = try function.construct(rt, modules_class, &.{}, modules_class);
    try testing.expectEqual(prototype, try object.get_prototype_of(rt, made));
}
