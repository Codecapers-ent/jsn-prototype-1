//
// Makes Bun.semver, with its functions satisfies and order, over bun-semver-core.zig, as Bun
// 1.4.5's src/semver_jsc/SemverObject.rs does.
//

const std = @import("std");
const core = @import("bun-semver-core.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const node_modules = @import("node-modules.zig");
const node_shared = @import("node-shared.zig");
const node_url = @import("node-url.zig");
const object = @import("../object.zig");
const runtime_state = @import("../runtime-state.zig");
const value_module = @import("../value.zig");

const NativeCall = define.NativeCall;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;
const argument = define.argument;

//
// Defines semver on the Bun object.
//
pub fn define_semver(rt: *Runtime, bun: Value, state: Value) Thrown!void {
    const semver = object.create_plain_object(rt);
    _ = node_shared.define_method_on(rt, semver, "satisfies", satisfies_body, 2, state, true);
    _ = node_shared.define_method_on(rt, semver, "order", order_body, 2, state, true);
    node_modules.define_enumerable(rt, bun, "semver", semver);
}

//
// Bun.semver.satisfies(version, range).
//
pub fn satisfies_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const allocator = node_url.allocator_of(rt);
    const version = try node_url.text_argument(rt, argument(call, 0));
    defer allocator.free(version);
    const range = try node_url.text_argument(rt, argument(call, 1));
    defer allocator.free(range);
    const is_satisfied = core.satisfies(allocator, version, range) catch {
        node_url.out_of_memory(rt);
    };
    return value_module.from_boolean(is_satisfied);
}

//
// Bun.semver.order(left, right): -1, 0 or 1.
//
pub fn order_body(rt: *Runtime, call: *const NativeCall) Thrown!Value {
    const allocator = node_url.allocator_of(rt);
    const left = try node_url.text_argument(rt, argument(call, 0));
    defer allocator.free(left);
    const right = try node_url.text_argument(rt, argument(call, 1));
    defer allocator.free(right);
    switch (core.order(left, right)) {
        .order => |found| {
            return switch (found) {
                .lt => value_module.from_number(-1),
                .eq => value_module.from_number(0),
                .gt => value_module.from_number(1),
            };
        },
        .invalid => |input| {
            const message = std.fmt.allocPrint(allocator, "Invalid SemVer: {s}\n", .{input}) catch {
                node_url.out_of_memory(rt);
            };
            defer allocator.free(message);
            return errors.throw_error(rt, .@"error", message);
        },
    }
}

test {
    _ = @import("bun-semver.test.zig");
}
