//
// node:internal/globals/fetch: the globals node takes from its bundled undici
// (deps/undici, version 8.14.1, built from index-fetch.js), translated from undici's
// JavaScript into Zig. Each part lives in the file named after undici's: the Web IDL
// conversions in node-webidl.zig and Headers in node-fetch-headers.zig. node-modules.zig
// evaluates the module by calling evaluate_fetch here. docs/fetch.md explains the design.
//

const std = @import("std");
const node_fetch_headers = @import("node-fetch-headers.zig");
const node_modules = @import("node-modules.zig");
const node_shared = @import("node-shared.zig");
const runtime_state = @import("../runtime-state.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const Value = value_module.Value;

//
// Defines the globals, writable, not enumerable and configurable, as node defines the
// ones it takes from undici, and fills the module's exports. The dependencies are
// node:internal/errors and node:util, in that order.
//
pub fn evaluate_fetch(rt: *Runtime, index: u64) Thrown!void {
    const state = node_shared.make_state(rt);
    for ([_][]const u8{ "inspect", "formatWithOptions", "types" }) |name| {
        node_shared.state_set(rt, state, name, try node_modules.dependency_export(rt, index, 1, name));
    }
    const headers = try node_fetch_headers.create_headers_class(rt, state);
    node_shared.define_global(rt, "Headers", headers, false);
    try node_modules.set_export(rt, index, "Headers", headers);
    assert(value_module.is_object(headers));
}
