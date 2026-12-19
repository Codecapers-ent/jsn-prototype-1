//
// Checks that the native built-in modules refuse bad arguments the way JavaScript code
// sees it: every function a module exports, and every method of the classes it exports,
// called and constructed with arguments of the wrong kind, either returns or throws a
// value, and never stops the runtime. The modules with effects outside the program that
// such a call could start, such as a process, a socket, a test run or console output,
// are left out.
//

const std = @import("std");
const array = @import("../array.zig");
const conversions = @import("../conversions.zig");
const function = @import("../function.zig");
const node_modules_test = @import("node-modules.test.zig");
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

//
// The modules whose exports the test calls, by the export holding the module object.
//
const checked_modules = [_][]const u8{
    "node:assert",
    "node:assert/strict",
    "node:async_hooks",
    "node:buffer",
    "node:crypto",
    "node:diagnostics_channel",
    "node:events",
    "node:fs",
    "node:fs/promises",
    "node:module",
    "node:os",
    "node:path",
    "node:path/posix",
    "node:perf_hooks",
    "node:querystring",
    "node:stream",
    "node:stream/consumers",
    "node:stream/promises",
    "node:stream/web",
    "node:string_decoder",
    "node:timers",
    "node:timers/promises",
    "node:url",
    "node:util",
    "node:util/types",
    "node:zlib",
};

//
// Modules with no default export, by each export the test calls.
//
const checked_exports = [_][2][]const u8{
    .{ "node:internal/mime", "MIMEType" },
    .{ "node:internal/mime", "MIMEParams" },
    .{ "node:internal/util/comparisons", "isDeepEqual" },
    .{ "node:internal/util/comparisons", "isDeepStrictEqual" },
    .{ "node:internal/util/diff", "diff" },
    .{ "node:internal/util/parse_args/parse_args", "parseArgs" },
};

//
// Names a call must not reach, since they act outside the program or never return
// with arguments of the wrong kind either: none in the checked modules today, kept as
// the place to name one.
//
const skipped_names = [_][]const u8{ "constructor", "caller", "arguments" };

//
// Returns the own property names of `target` as an array, through Object.getOwnPropertyNames.
//
fn own_names(rt: *Runtime, target: Value) Value {
    const outcome = test_runtime.call(rt, "Object.getOwnPropertyNames", undefined_value, &.{target});
    return switch (outcome) {
        .value => |value| value,
        .thrown => array.create_array(rt, 0),
    };
}

//
// Reads a data property of `target` without running a getter, or undefined where the
// property is an accessor or missing.
//
fn data_property(rt: *Runtime, target: Value, key: Value) Value {
    var descriptor: object.PropertyDescriptor = .{};
    const found = object.get_own_property(rt, target, key, &descriptor) catch return undefined_value;
    if (!found or descriptor.getter != undefined_value or descriptor.setter != undefined_value) {
        return undefined_value;
    }
    return descriptor.value;
}

//
// Whether a key names something the test leaves alone: the names above, and a name that
// starts with an underscore, which node keeps for its own code's calls.
//
fn skipped(rt: *Runtime, key: Value) bool {
    if (value_module.is_string(key) and string.length_of(key) > 0) {
        const units = string.units_of(rt, key);
        if (string.unit_at(units, 0) == '_') {
            return true;
        }
    }
    for (skipped_names) |name| {
        if (string.equals_latin1(rt, key, name)) {
            return true;
        }
    }
    return false;
}

//
// Calls and constructs `callee` with each set of bad arguments, with `this` as given, and
// takes back any thrown value.
//
fn try_bad_calls(rt: *Runtime, callee: Value, this: Value, argument_sets: []const []const Value) void {
    for (argument_sets) |arguments| {
        _ = test_runtime.outcome_of(rt, function.call(rt, callee, this, arguments));
        if (object.is_constructor(callee)) {
            _ = test_runtime.outcome_of(rt, function.construct(rt, callee, arguments, callee));
        }
    }
}

//
// Calls every function property of `target`, and every method of the prototype of each
// function that has one, with each set of bad arguments.
//
fn check_functions(
    rt: *Runtime,
    target: Value,
    argument_sets: []const []const Value,
    depth: u32,
    instance: Value,
) !void {
    const names = own_names(rt, target);
    const length: u64 = @intFromFloat(value_module.to_number_unchecked(
        try object.get_property(rt, names, object.key_from_bytes(rt, "length")),
    ));
    var index: u64 = 0;
    while (index < length) : (index += 1) {
        const key = try object.get_property(rt, names, object.index_key(@intCast(index)));
        if (skipped(rt, key)) {
            continue;
        }
        const member = data_property(rt, target, conversions.to_property_key(rt, key) catch continue);
        if (!object.is_callable(member)) {
            continue;
        }
        if (instance != undefined_value) {
            try_bad_calls(rt, member, instance, argument_sets);
            continue;
        }
        try_bad_calls(rt, member, target, argument_sets);
        const plain = object.create_plain_object(rt);
        try_bad_calls(rt, member, plain, argument_sets);
        if (depth == 0) {
            const prototype = data_property(rt, member, object.key_from_bytes(rt, "prototype"));
            if (value_module.is_object(prototype)) {
                try check_functions(rt, prototype, argument_sets, depth + 1, undefined_value);
                // An instance made with no arguments, where the class allows that, takes
                // the bad arguments through each method too, past its receiver checks.
                if (object.is_constructor(member)) {
                    const made = test_runtime.outcome_of(rt, function.construct(rt, member, &.{}, member));
                    if (made == .value and value_module.is_object(made.value)) {
                        try check_functions(rt, prototype, argument_sets, depth + 1, made.value);
                    }
                }
            }
        }
    }
}

test "the built-in modules refuse bad arguments with a thrown value, never a crash" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const empty = object.create_plain_object(rt);
    const marker = symbol.create_symbol(rt, string.string_from_latin1(rt, "bad"));
    const argument_sets = [_][]const Value{
        &.{},
        &.{undefined_value},
        &.{value_module.null_value},
        &.{value_module.from_number(-1.5)},
        &.{empty},
        &.{marker},
        &.{ value_module.true_value, empty, value_module.from_number(-1.5) },
    };
    for (checked_modules) |path| {
        const module = modules.export_of(path, "default");
        if (!value_module.is_object(module)) {
            continue;
        }
        try check_functions(rt, module, &argument_sets, 0, undefined_value);
    }
    const holder = object.create_plain_object(rt);
    for (checked_exports) |entry| {
        const value = modules.export_of(entry[0], entry[1]);
        try object.set_property(rt, holder, object.key_from_bytes(rt, entry[1]), value);
    }
    try check_functions(rt, holder, &argument_sets, 0, undefined_value);
}
