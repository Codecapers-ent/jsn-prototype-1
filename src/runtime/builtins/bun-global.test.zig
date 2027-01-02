//
// Tests the Bun global as a program has it: every built-in module is evaluated in process, each
// call of bun-global-cases.test.zig is made on the Bun object, and its result has to be what Bun
// 1.4.5 gives. compat/bun checks compiled programs against Bun itself.
//

const builtin = @import("builtin");
const std = @import("std");
const bun_global_cases = @import("bun-global-cases.test.zig");
const bun_program = @import("bun-program.zig");
const bun_sink = @import("bun-sink.zig");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const event_loop = @import("../event-loop.zig");
const function = @import("../function.zig");
const node_buffer = @import("node-buffer.zig");
const node_modules_test = @import("node-modules.test.zig");
const node_shared = @import("node-shared.zig");
const node_url = @import("node-url.zig");
const object = @import("../object.zig");
const operators = @import("../operators.zig");
const runtime_state = @import("../runtime-state.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const expectEqual = std.testing.expectEqual;
const expectEqualStrings = std.testing.expectEqualStrings;
const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const attribute = @import("../property-table.zig").attribute;
const undefined_value = value_module.undefined_value;

//
// Keeps the value a promise gave.
//
fn keep_value_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    node_shared.state_set(rt, node_shared.state_of(call), "value", define.argument(call, 0));
    return undefined_value;
}

//
// Keeps the error a promise was rejected with.
//
fn keep_error_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const held = node_shared.state_of(call);
    node_shared.state_set(rt, held, "failed", value_module.true_value);
    node_shared.state_set(rt, held, "value", define.argument(call, 0));
    return undefined_value;
}

//
// Returns what a promise gives, or throws its error, after the event loop ran; any other value as
// it is.
//
fn settled(rt: *Runtime, value: Value) Thrown!Value {
    if (!value_module.is_object(value)) {
        return value;
    }
    const class = try node_shared.read_global(rt, "Promise");
    if (!try operators.ordinary_has_instance(rt, class, value)) {
        return value;
    }
    const held = node_shared.make_state(rt);
    const next = node_shared.make_plain_function(rt, keep_value_body, "", 1, held);
    const failed = node_shared.make_plain_function(rt, keep_error_body, "", 1, held);
    _ = try node_shared.call_method(rt, value, "then", &.{ next, failed });
    _ = event_loop.run_event_loop(rt);
    const given = try node_shared.state_get(rt, held, "value");
    if (try node_shared.state_get(rt, held, "failed") == value_module.true_value) {
        return runtime_state.throw_value(rt, given);
    }
    return given;
}

//
// Returns the value at a dotted path from `start`, such as "peek.status", and what holds it.
//
fn member(rt: *Runtime, start: Value, path: []const u8) Thrown![2]Value {
    var holder = undefined_value;
    var found = start;
    var parts = std.mem.splitScalar(u8, path, '.');
    while (parts.next()) |part| {
        holder = found;
        found = try node_shared.property(rt, holder, part);
    }
    return .{ holder, found };
}

//
// Calls the function at a dotted path from `start` with an array of arguments.
//
fn call_path(rt: *Runtime, start: Value, path: []const u8, arguments: Value) Thrown!Value {
    const found = try member(rt, start, path);
    const reflect = try node_shared.read_global(rt, "Reflect");
    return node_shared.call_method(rt, reflect, "apply", &.{ found[1], found[0], arguments });
}

//
// Takes the first item, a dotted path, off an array and returns it as text the caller frees.
//
fn take_path(rt: *Runtime, list: Value) Thrown![]u8 {
    const first = try node_shared.call_method(rt, list, "shift", &.{});
    return node_url.utf8_of_string(rt, first);
}

//
// Makes the value an object of the small language stands for: {"$new": [class, ...arguments]},
// {"$call": [function, ...arguments]}, {"$get": path}, {"$bytes": [...]}, {"$number": text} or
// {"$undefined": 0}. Returns null for any other object.
//
fn special_value(rt: *Runtime, name: []const u8, given: Value) Thrown!?Value {
    const global = runtime_state.intrinsic(rt, .global_object);
    if (std.mem.eql(u8, name, "$undefined")) {
        return undefined_value;
    }
    if (std.mem.eql(u8, name, "$number")) {
        return try node_shared.call_method(rt, global, "Number", &.{given});
    }
    if (std.mem.eql(u8, name, "$bytes")) {
        const class = try node_shared.read_global(rt, "Uint8Array");
        return try node_shared.call_method(rt, class, "from", &.{given});
    }
    if (std.mem.eql(u8, name, "$get")) {
        const path = node_url.utf8_of_string(rt, given);
        defer node_url.allocator_of(rt).free(path);
        return (try member(rt, global, path))[1];
    }
    const is_new = std.mem.eql(u8, name, "$new");
    if (!is_new and !std.mem.eql(u8, name, "$call")) {
        return null;
    }
    const list = try made_value(rt, given);
    const path = try take_path(rt, list);
    defer node_url.allocator_of(rt).free(path);
    if (!is_new) {
        return try call_path(rt, global, path, list);
    }
    const class = (try member(rt, global, path))[1];
    const reflect = try node_shared.read_global(rt, "Reflect");
    return try node_shared.call_method(rt, reflect, "construct", &.{ class, list });
}

//
// Returns a parsed JSON value with the objects of the small language replaced by what they mean.
//
fn made_value(rt: *Runtime, given: Value) Thrown!Value {
    if (!value_module.is_object(given)) {
        return given;
    }
    const class = try node_shared.read_global(rt, "Object");
    const keys = try node_shared.call_method(rt, class, "keys", &.{given});
    const count = try node_shared.array_length(rt, keys);
    const array = try node_shared.read_global(rt, "Array");
    if (try node_shared.call_method(rt, array, "isArray", &.{given}) == value_module.true_value) {
        const list = node_shared.make_array(rt);
        for (0..count) |index| {
            const item = try made_value(rt, try node_shared.array_at(rt, given, index));
            _ = try node_shared.array_push(rt, list, item);
        }
        return list;
    }
    const made = object.create_plain_object(rt);
    for (0..count) |index| {
        const name = node_url.utf8_of_string(rt, try node_shared.array_at(rt, keys, index));
        defer node_url.allocator_of(rt).free(name);
        const held = try node_shared.property(rt, given, name);
        if (count == 1) {
            if (try special_value(rt, name, held)) |special| {
                return special;
            }
        }
        define.define_value(rt, made, name, try made_value(rt, held), attribute.default_data);
    }
    return made;
}

//
// Returns the arguments a case gives, made afresh.
//
fn case_arguments(rt: *Runtime, written: []const u8) Thrown!Value {
    const json = try node_shared.read_global(rt, "JSON");
    const source = node_url.value_of_utf8(rt, written);
    return made_value(rt, try node_shared.call_method(rt, json, "parse", &.{source}));
}

//
// Calls what a case names on the Bun object. "a(b)" gives the result of b to a, with the secret a
// token was made with for CSRF.verify, and a name that ends in ".slice" or ".length" gives the
// start or the length of a result that is another one each time.
//
fn case_result(rt: *Runtime, bun: Value, name: []const u8, written: []const u8) Thrown!Value {
    const arguments = try case_arguments(rt, written);
    if (std.mem.indexOfScalar(u8, name, '(')) |place| {
        const inner = name[place + 1 .. name.len - 1];
        const made = try settled(rt, try call_path(rt, bun, inner, arguments));
        const list = node_shared.make_array(rt);
        _ = try node_shared.array_push(rt, list, made);
        const options = try node_shared.array_at(rt, arguments, 1);
        if (std.mem.startsWith(u8, name, "CSRF")) {
            const given = object.create_plain_object(rt);
            const class = try node_shared.read_global(rt, "Object");
            _ = try node_shared.call_method(rt, class, "assign", &.{ given, options });
            const secret = node_shared.text_value(rt, "s");
            try node_shared.set_property(rt, given, "secret", secret);
            try node_shared.set_property(rt, given, "expiresIn", undefined_value);
            _ = try node_shared.array_push(rt, list, given);
        } else if (std.mem.indexOf(u8, written, "windowBits") != null) {
            _ = try node_shared.array_push(rt, list, options);
        }
        return settled(rt, try call_path(rt, bun, name[0..place], list));
    }
    for ([_][]const u8{ ".slice", ".length" }) |ending| {
        if (std.mem.endsWith(u8, name, ending)) {
            const path = name[0 .. name.len - ending.len];
            const given = try settled(rt, try call_path(rt, bun, path, arguments));
            if (std.mem.eql(u8, ending, ".length")) {
                return node_shared.property(rt, given, "length");
            }
            const end = test_runtime.number(13);
            return node_shared.call_method(rt, given, "slice", &.{ test_runtime.number(0), end });
        }
    }
    return settled(rt, try call_path(rt, bun, name, arguments));
}

//
// Returns a result as text: text as it is, bytes as their numbers, a form as its entries, an
// object as JSON and any other value as String gives it.
//
fn shown(rt: *Runtime, modules: *node_modules_test.NativeModules, value: Value) Thrown!Value {
    const global = runtime_state.intrinsic(rt, .global_object);
    if (value_module.is_string(value)) {
        return value;
    }
    if (bun_program.is_bytes(value)) {
        const bytes = try node_buffer.bytes_argument(rt, value);
        const copied = try bun_program.make_uint8_array_of(rt, bytes);
        const numbers = try node_shared.call_method(rt, copied, "join", &.{});
        const start = node_shared.text_value(rt, "bytes ");
        return node_shared.call_method(rt, start, "concat", &.{numbers});
    }
    const form = modules.export_of("node:internal/globals/fetch", "FormData");
    if (try operators.ordinary_has_instance(rt, form, value)) {
        const array = try node_shared.read_global(rt, "Array");
        const entries = try node_shared.call_method(rt, array, "from", &.{value});
        return node_shared.call_method(rt, entries, "join", &.{});
    }
    const json = try node_shared.read_global(rt, "JSON");
    const written = try node_shared.call_method(rt, json, "stringify", &.{value});
    if (written != undefined_value) {
        return written;
    }
    return node_shared.call_method(rt, global, "String", &.{value});
}

//
// Returns "throws <name>: <message>" for an error, as the cases write one.
//
fn shown_error(rt: *Runtime, thrown: Value) Thrown!Value {
    const start = node_shared.text_value(rt, "throws ");
    const name = try node_shared.property(rt, thrown, "name");
    const message = try node_shared.property(rt, thrown, "message");
    const colon = node_shared.text_value(rt, ": ");
    return node_shared.call_method(rt, start, "concat", &.{ name, colon, message });
}

//
// Returns what a call gave as the cases write it, which the caller frees.
//
fn outcome_text(
    rt: *Runtime,
    modules: *node_modules_test.NativeModules,
    outcome: test_runtime.Outcome,
) Thrown![]u8 {
    var result: Value = undefined;
    switch (outcome) {
        .value => |value| result = try shown(rt, modules, value),
        .thrown => |thrown| result = try shown_error(rt, thrown),
    }
    return node_url.utf8_of_string(rt, try conversions.to_string(rt, result));
}

//
// Makes the calls of a table on the Bun object, prints each whose result differs from Bun's and
// returns how many differ.
//
fn differing_cases(
    rt: *Runtime,
    modules: *node_modules_test.NativeModules,
    bun: Value,
    cases: []const [3][]const u8,
) Thrown!u64 {
    var failures: u64 = 0;
    for (cases, 0..) |case, index| {
        const outcome = test_runtime.outcome_of(rt, case_result(rt, bun, case[0], case[1]));
        const written = try outcome_text(rt, modules, outcome);
        defer node_url.allocator_of(rt).free(written);
        if (!std.mem.eql(u8, case[2], written)) {
            failures += 1;
            std.debug.print("case {d}: {s} {s}\n  Bun gives {s}\n  jsn gives {s}\n", .{
                index,
                case[0],
                case[1],
                case[2],
                written,
            });
        }
    }
    return failures;
}

test "the Bun global's functions give what Bun gives" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const bun = modules.export_of("node:internal/globals/bun", "default");
    var failures = try differing_cases(rt, &modules, bun, &bun_global_cases.cases);
    if (builtin.os.tag == .linux) {
        failures += try differing_cases(rt, &modules, bun, &bun_global_cases.linux_cases);
    }
    try expectEqual(@as(u64, 0), failures);
}

//
// The calls made one after another on one ArrayBufferSink: the method, its arguments and what Bun
// 1.4.5 gives.
//
const sink_steps = [_][3][]const u8{
    .{ "start", "[{\"stream\":true,\"asUint8Array\":true}]", "undefined" },
    .{ "write", "[\"ab\"]", "2" },
    .{ "write", "[{\"$bytes\":[1,2]}]", "2" },
    .{ "flush", "[]", "bytes 97,98,1,2" },
    .{ "write", "[\"\\u00e9\"]", "2" },
    .{ "end", "[]", "bytes 195,169" },
    .{ "end", "[]", "bytes " },
    .{ "start", "[{}]", "undefined" },
    .{ "write", "[5]", "throws TypeError: " ++ bun_sink.chunk_message },
    .{ "write", "[null]", "throws TypeError: " ++ bun_sink.chunk_message },
    .{ "write", "[]", "throws TypeError: " ++ bun_sink.chunk_message },
    .{ "write", "[\"x\"]", "1" },
    .{ "ref", "[]", "undefined" },
    .{ "unref", "[]", "undefined" },
    .{ "end", "[]", "bytes 120" },
    .{ "close", "[]", "undefined" },
    .{ "write", "[\"y\"]", "throws Error: " ++ bun_sink.closed_message },
};

test "an ArrayBufferSink gives what Bun's gives" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const bun = modules.export_of("node:internal/globals/bun", "default");
    const class = try node_shared.property(rt, bun, "ArrayBufferSink");
    const sink = try function.construct(rt, class, &.{}, class);
    for (sink_steps) |step| {
        const arguments = try case_arguments(rt, step[1]);
        const outcome = test_runtime.outcome_of(rt, call_path(rt, sink, step[0], arguments));
        const written = try outcome_text(rt, &modules, outcome);
        defer node_url.allocator_of(rt).free(written);
        try expectEqualStrings(step[2], written);
    }
}
