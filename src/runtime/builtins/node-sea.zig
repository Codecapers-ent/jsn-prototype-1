//
// Implements node:sea in Zig, following lib/sea.js from Node v26.15.0: isSea, getAsset,
// getRawAsset, getAssetAsBlob and getAssetKeys. A jsn executable is compiled ahead of time
// and carries no single executable application blob, so isSea gives false, as node gives
// for a program it runs from a file, and every asset function checks its arguments and then
// throws node's ERR_NOT_IN_SINGLE_EXECUTABLE_APPLICATION. node-modules.zig evaluates the
// module by calling evaluate_sea here. docs/node-modules.md explains how native modules
// work.
//

const std = @import("std");
const define = @import("define.zig");
const function = @import("../function.zig");
const node_modules = @import("node-modules.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const runtime_state = @import("../runtime-state.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;
const attribute = @import("../property-table.zig").attribute;
const undefined_value = value_module.undefined_value;

//
// Fills node:sea's exports in node's module.exports order, with the same values in the
// default export object. The one dependency is node:internal/errors.
//
pub fn evaluate_sea(rt: *Runtime, index: u64) Thrown!void {
    const state = node_shared.make_state(rt);
    const error_names = [_][]const u8{ "validateString", "ERR_NOT_IN_SINGLE_EXECUTABLE_APPLICATION" };
    for (error_names) |name| {
        const value = try node_modules.dependency_export(rt, index, 0, name);
        node_shared.state_set(rt, state, name, value);
    }
    const is_sea_function = define.create_function(rt, is_sea, define.key_of(rt, "isSea"), 0);
    define.slots_of(is_sea_function)[0] = state;
    const functions = [_]struct { name: []const u8, value: Value }{
        .{ .name = "isSea", .value = is_sea_function },
        .{ .name = "getAsset", .value = node_shared.make_plain_function(rt, get_asset, "getAsset", 2, state) },
        .{ .name = "getRawAsset", .value = node_shared.make_plain_function(rt, get_raw_asset, "getRawAsset", 1, state) },
        .{ .name = "getAssetAsBlob", .value = node_shared.make_plain_function(rt, get_asset_as_blob, "getAssetAsBlob", 2, state) },
        .{ .name = "getAssetKeys", .value = node_shared.make_plain_function(rt, get_asset_keys, "getAssetKeys", 0, state) },
    };
    const exports = object.create_plain_object(rt);
    for (functions) |entry| {
        node_shared.define_data(rt, exports, entry.name, entry.value, attribute.default_data);
        try node_modules.set_export(rt, index, entry.name, entry.value);
    }
    try node_modules.set_export(rt, index, "default", exports);
    assert(value_module.is_object(exports));
}

//
// isSea(): false, since a jsn executable carries no single executable application blob.
//
pub fn is_sea(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    _ = rt;
    _ = call;
    return value_module.false_value;
}

//
// Throws node's ERR_NOT_IN_SINGLE_EXECUTABLE_APPLICATION.
//
pub fn throw_not_in_sea(rt: *Runtime, state: Value) Thrown {
    const constructor = try node_shared.state_get(rt, state, "ERR_NOT_IN_SINGLE_EXECUTABLE_APPLICATION");
    return node_shared.throw_node_error(rt, constructor, &.{});
}

//
// Checks a key as node's getRawAsset does, then throws, since there is no asset to give.
//
pub fn raw_asset(rt: *Runtime, state: Value, key: Value) Thrown!Value {
    const validate_string = try node_shared.state_get(rt, state, "validateString");
    const label = node_shared.text_value(rt, "key");
    _ = try function.call(rt, validate_string, undefined_value, &.{ key, label });
    return throw_not_in_sea(rt, state);
}

//
// getRawAsset(key): checks the key, then throws ERR_NOT_IN_SINGLE_EXECUTABLE_APPLICATION.
//
pub fn get_raw_asset(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return raw_asset(rt, node_shared.state_of(call), argument(call, 0));
}

//
// getAsset(key, encoding): checks the encoding when one is given and the key, then throws.
//
pub fn get_asset(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const state = node_shared.state_of(call);
    const encoding = argument(call, 1);
    if (encoding != undefined_value) {
        const validate_string = try node_shared.state_get(rt, state, "validateString");
        const label = node_shared.text_value(rt, "encoding");
        _ = try function.call(rt, validate_string, undefined_value, &.{ encoding, label });
    }
    return raw_asset(rt, state, argument(call, 0));
}

//
// getAssetAsBlob(key, options): checks the key, then throws.
//
pub fn get_asset_as_blob(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return raw_asset(rt, node_shared.state_of(call), argument(call, 0));
}

//
// getAssetKeys(): throws, since there are no assets.
//
pub fn get_asset_keys(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    return throw_not_in_sea(rt, node_shared.state_of(call));
}

test {
    _ = @import("node-sea.test.zig");
}
