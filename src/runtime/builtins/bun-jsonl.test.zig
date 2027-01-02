//
// Tests bun-jsonl.zig: the values of complete lines, how far they reach, and the errors, against
// Bun 1.4.5.
//

const bun_jsonl = @import("bun-jsonl.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const runtime_state = @import("../runtime-state.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const Runtime = runtime_state.Runtime;
const Value = value_module.Value;
const undefined_value = value_module.undefined_value;

//
// Returns what the method `name` of a Bun.JSONL on a new object gives for one argument.
//
fn call(rt: *Runtime, name: []const u8, input: Value) !test_runtime.Outcome {
    const bun = object.create_plain_object(rt);
    try bun_jsonl.define_jsonl(rt, bun, object.create_plain_object(rt));
    const target = try node_shared.property(rt, bun, "JSONL");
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

test "Bun.JSONL.parse gives the value of each line" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    try expect_json(rt, "parse", "{\"a\":1}\n{\"b\":2}\n", "[{\"a\":1},{\"b\":2}]");
    try expect_json(rt, "parse", "{\"a\":1}\nx", "[{\"a\":1}]");
    try expect_json(rt, "parse", "", "[]");
    try expect_syntax_error(rt, "parse", "nul\n");
}

test "Bun.JSONL.parseChunk says how far the values reach" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    try expect_json(
        rt,
        "parseChunk",
        "{\"a\":1}\n{\"b",
        "{\"values\":[{\"a\":1}],\"read\":7,\"done\":false,\"error\":null}",
    );
    try expect_json(
        rt,
        "parseChunk",
        "1\n2",
        "{\"values\":[1,2],\"read\":3,\"done\":true,\"error\":null}",
    );
    try expect_json(
        rt,
        "parseChunk",
        "1 2",
        "{\"values\":[1],\"read\":1,\"done\":false,\"error\":{}}",
    );
}
