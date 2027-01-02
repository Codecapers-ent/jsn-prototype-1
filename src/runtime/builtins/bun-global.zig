//
// Makes the Bun global, the object that holds Bun's own functions and constants, as
// src/jsc/bindings/BunObject.cpp of Bun 1.4.5 lists them. Each group of functions is in a file
// of its own, named bun-<group>.zig, and defines its members on the object made here.
// node-modules.zig evaluates the module by calling evaluate_bun. docs/bun.md says which parts of
// Bun's API jsn gives.
//

const std = @import("std");
const bun_color = @import("bun-color.zig");
const bun_csrf = @import("bun-csrf.zig");
const bun_deep_equals = @import("bun-deep-equals.zig");
const bun_inspect = @import("bun-inspect.zig");
const bun_json5 = @import("bun-json5.zig");
const bun_jsonc = @import("bun-jsonc.zig");
const bun_jsonl = @import("bun-jsonl.zig");
const bun_markdown = @import("bun-markdown.zig");
const bun_program = @import("bun-program.zig");
const bun_semver = @import("bun-semver.zig");
const bun_sink = @import("bun-sink.zig");
const bun_streams = @import("bun-streams.zig");
const bun_strings = @import("bun-strings.zig");
const bun_toml = @import("bun-toml.zig");
const bun_xml = @import("bun-xml.zig");
const bun_yaml = @import("bun-yaml.zig");
const define = @import("define.zig");
const node_modules = @import("node-modules.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const value_module = @import("../value.zig");

const assert = std.debug.assert;
const Runtime = runtime_state.Runtime;
const Thrown = runtime_state.Thrown;
const attribute = property_table.attribute;

//
// Makes the Bun object, fills it and defines the Bun global, which Bun makes neither writable,
// enumerable nor configurable, and the module's default export.
//
pub fn evaluate_bun(rt: *Runtime, index: u64) Thrown!void {
    const bun = object.create_plain_object(rt);
    const state = try bun_program.make_program_state(rt, index);
    node_shared.state_set(rt, state, "bun", bun);
    try bun_program.define_program(rt, bun, state);
    try bun_strings.define_strings(rt, bun, state);
    try bun_toml.define_toml(rt, bun, state);
    try bun_xml.define_xml(rt, bun, state);
    try bun_jsonc.define_jsonc(rt, bun, state);
    try bun_jsonl.define_jsonl(rt, bun, state);
    try bun_yaml.define_yaml(rt, bun, state);
    try bun_markdown.define_markdown(rt, bun, state);
    try bun_json5.define_json5(rt, bun, state);
    try bun_streams.define_streams(rt, bun, state);
    try bun_sink.define_sink(rt, bun, state);
    try bun_csrf.define_csrf(rt, bun, state);
    try bun_deep_equals.define_deep_equals(rt, bun, state);
    try bun_inspect.define_inspect(rt, bun, state);
    try bun_color.define_color(rt, bun, state);
    try bun_semver.define_semver(rt, bun, state);
    node_shared.define_tag(rt, bun, "Bun");
    const global = runtime_state.intrinsic(rt, .global_object);
    assert(value_module.is_object(global));
    define.define_value(rt, global, "Bun", bun, 0);
    try node_modules.set_export(rt, index, "default", bun);
}

test {
    _ = @import("bun-global.test.zig");
}
