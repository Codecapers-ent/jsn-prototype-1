//
// Tests bun-yaml.zig: documents parsed, refused and written, against Bun 1.4.5.
//

const std = @import("std");
const bun_yaml = @import("bun-yaml.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const runtime_state = @import("../runtime-state.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const Runtime = runtime_state.Runtime;
const Value = value_module.Value;
const testing = std.testing;
const undefined_value = value_module.undefined_value;

//
// Returns what the method `name` of a Bun.YAML on a new object gives for one argument.
//
fn call(rt: *Runtime, name: []const u8, input: Value) !test_runtime.Outcome {
    const bun = object.create_plain_object(rt);
    try bun_yaml.define_yaml(rt, bun, object.create_plain_object(rt));
    const target = try node_shared.property(rt, bun, "YAML");
    return test_runtime.outcome_of(rt, node_shared.call_method(rt, target, name, &.{input}));
}

//
// Checks that the JSON of what the method `name` gives for the text `input` is `expected`.
//
fn expect_json(rt: *Runtime, name: []const u8, input: []const u8, expected: []const u8) !void {
    const outcome = try call(rt, name, test_runtime.text(rt, input));
    const written = test_runtime.call(rt, "JSON.stringify", undefined_value, &.{outcome.value});
    try test_runtime.expect_text(rt, written, expected);
}

//
// Checks that the method `name` throws a SyntaxError for the text `input`.
//
fn expect_syntax_error(rt: *Runtime, name: []const u8, input: []const u8) !void {
    const outcome = try call(rt, name, test_runtime.text(rt, input));
    try test_runtime.expect_thrown(rt, outcome, "SyntaxError");
}

//
// Checks that the value of the JSON text `input` is written as `expected`, indented by two spaces.
//
fn expect_written(rt: *Runtime, input: []const u8, expected: []const u8) !void {
    const bun = object.create_plain_object(rt);
    try bun_yaml.define_yaml(rt, bun, object.create_plain_object(rt));
    const target = try node_shared.property(rt, bun, "YAML");
    const text = test_runtime.text(rt, input);
    const value = test_runtime.call(rt, "JSON.parse", undefined_value, &.{text}).value;
    const arguments = [_]Value{ value, value_module.null_value, test_runtime.number(2) };
    const outcome = test_runtime.outcome_of(
        rt,
        node_shared.call_method(rt, target, "stringify", &arguments),
    );
    try test_runtime.expect_text(rt, outcome, expected);
}

test "Bun.YAML.parse makes values, shares aliased ones and throws a SyntaxError" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    try expect_json(
        rt,
        "parse",
        "a: &x {b: 1}\n? [1, 2]\n: *x\na: 2\n",
        "{\"a\":2,\"1,2\":{\"b\":1}}",
    );
    try expect_json(rt, "parse", "<<: {a: 1}\na: 2", "{\"a\":2}");
    try expect_syntax_error(rt, "parse", "a: [1");
    const cycle = try call(rt, "parse", test_runtime.text(rt, "&a [*a]"));
    const first = try object.get_property(rt, cycle.value, object.key_from_number(rt, 0));
    try testing.expectEqual(cycle.value, first);
}

test "Bun.YAML.stringify quotes what would be read back as something else" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    try expect_written(
        rt,
        "{\"a\":1,\"b\":[\"x\",{\"c\":null}],\"d\":{}}",
        "a: 1\nb:\n  - x\n  - c: null\nd: {}",
    );
    try expect_written(
        rt,
        "[\"true\",\"1.5\",\"a: b\",\"a b\",\"it's\",\"\"]",
        "- \"true\"\n- \"1.5\"\n- \"a: b\"\n- a b\n- \"it's\"\n- \"\"",
    );
}
