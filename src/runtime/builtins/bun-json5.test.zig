//
// Tests bun-json5.zig: documents parsed, refused and written, against Bun 1.4.5.
//

const bun_json5 = @import("bun-json5.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const runtime_state = @import("../runtime-state.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const Runtime = runtime_state.Runtime;
const Value = value_module.Value;
const undefined_value = value_module.undefined_value;

//
// Returns what the method `name` of a Bun.JSON5 on a new object gives for one argument.
//
fn call(rt: *Runtime, name: []const u8, input: Value) !test_runtime.Outcome {
    const bun = object.create_plain_object(rt);
    try bun_json5.define_json5(rt, bun, object.create_plain_object(rt));
    const target = try node_shared.property(rt, bun, "JSON5");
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
    try bun_json5.define_json5(rt, bun, object.create_plain_object(rt));
    const target = try node_shared.property(rt, bun, "JSON5");
    const text = test_runtime.text(rt, input);
    const value = test_runtime.call(rt, "JSON.parse", undefined_value, &.{text}).value;
    const arguments = [_]Value{ value, value_module.null_value, test_runtime.number(2) };
    const outcome = test_runtime.outcome_of(
        rt,
        node_shared.call_method(rt, target, "stringify", &arguments),
    );
    try test_runtime.expect_text(rt, outcome, expected);
}

test "Bun.JSON5.parse makes values and throws a SyntaxError" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    try expect_json(
        rt,
        "parse",
        "{a: 'x', b: [1, .5, 0x10,], /* c */ c: 2}",
        "{\"a\":\"x\",\"b\":[1,0.5,16],\"c\":2}",
    );
    try expect_syntax_error(rt, "parse", "{a");
    try test_runtime.expect_thrown(rt, try call(rt, "parse", undefined_value), "TypeError");
}

test "Bun.JSON5.stringify quotes only what needs it and ends indented lines with commas" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    try expect_written(
        rt,
        "{\"a-b\":1,\"c\":\"it's\",\"d\":[],\"e\":[true]}",
        "{\n  'a-b': 1,\n  c: 'it\\'s',\n  d: [],\n  e: [\n    true,\n  ],\n}",
    );
    try expect_written(rt, "{}", "{}");
}
