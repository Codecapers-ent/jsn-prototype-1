//
// Tests bun-toml.zig: values, tables and dates parsed, the errors of a wrong document, and
// documents written, against results of Bun 1.4.5.
//

const std = @import("std");
const bun_toml = @import("bun-toml.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const runtime_state = @import("../runtime-state.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const Runtime = runtime_state.Runtime;
const Value = value_module.Value;
const undefined_value = value_module.undefined_value;

//
// Returns a Bun.TOML on a new object.
//
fn make_toml(rt: *Runtime) !Value {
    const bun = object.create_plain_object(rt);
    try bun_toml.define_toml(rt, bun, object.create_plain_object(rt));
    return node_shared.property(rt, bun, "TOML");
}

//
// Checks that the JSON of a parsed document is `expected`.
//
fn expect_parsed(rt: *Runtime, document: []const u8, expected: []const u8) !void {
    const toml = try make_toml(rt);
    const text = test_runtime.text(rt, document);
    const value = try node_shared.call_method(rt, toml, "parse", &.{text});
    try test_runtime.expect_text(
        rt,
        test_runtime.call(rt, "JSON.stringify", undefined_value, &.{value}),
        expected,
    );
    const written = test_runtime.outcome_of(
        rt,
        node_shared.call_method(rt, toml, "stringify", &.{value}),
    );
    const again = try node_shared.call_method(rt, toml, "parse", &.{written.value});
    try test_runtime.expect_text(
        rt,
        test_runtime.call(rt, "JSON.stringify", undefined_value, &.{again}),
        expected,
    );
}

//
// Checks that parsing `document` throws a SyntaxError.
//
fn expect_syntax_error(rt: *Runtime, document: []const u8) !void {
    const toml = try make_toml(rt);
    const text = test_runtime.text(rt, document);
    try test_runtime.expect_thrown(
        rt,
        test_runtime.outcome_of(rt, node_shared.call_method(rt, toml, "parse", &.{text})),
        "SyntaxError",
    );
}

test "parse reads values, tables and arrays of tables in the document's order" {
    var tested: test_runtime.TestRuntime = undefined;
    tested.init();
    defer tested.deinit();
    const rt = tested.rt;
    try expect_parsed(
        rt,
        "a = 1\n[b]\nc = [\"x\", 2]\nd = 1.5\n",
        "{\"a\":1,\"b\":{\"c\":[\"x\",2],\"d\":1.5}}",
    );
    try expect_parsed(
        rt,
        "[x]\n[x.y]\n[[z]]\na=0x1F\n[[z]]\n[z.w]\nk='''\nq'''\n",
        "{\"x\":{\"y\":{}},\"z\":[{\"a\":31},{\"w\":{\"k\":\"q\"}}]}",
    );
}

test "parse gives Temporal objects for dates and times, and stringify writes them" {
    var tested: test_runtime.TestRuntime = undefined;
    tested.init();
    defer tested.deinit();
    const rt = tested.rt;
    try expect_parsed(
        rt,
        "a=1979-05-27T00:32:00.5-07:00\nb=1979-05-27T07:32:00\nc=1979-05-27\nd=07:32:00\n",
        "{\"a\":\"1979-05-27T07:32:00.5Z\",\"b\":\"1979-05-27T07:32:00\"," ++
            "\"c\":\"1979-05-27\",\"d\":\"07:32:00\"}",
    );
}

test "parse throws a SyntaxError for a document that is not TOML" {
    var tested: test_runtime.TestRuntime = undefined;
    tested.init();
    defer tested.deinit();
    const rt = tested.rt;
    try expect_syntax_error(rt, "a = ");
    try expect_syntax_error(rt, "a=1\na=2");
    try expect_syntax_error(rt, "[a]\n[a]");
    try expect_syntax_error(rt, "a=9007199254740993");
}
