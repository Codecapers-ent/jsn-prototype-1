//
// Tests bun-xml.zig: the compact object and the node tree of a document, the errors of a wrong
// one, and documents written, against results of Bun 1.4.5.
//

const std = @import("std");
const bun_xml = @import("bun-xml.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const runtime_state = @import("../runtime-state.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const Runtime = runtime_state.Runtime;
const Value = value_module.Value;
const undefined_value = value_module.undefined_value;

//
// Returns a Bun.XML on a new object.
//
fn make_xml(rt: *Runtime) !Value {
    const bun = object.create_plain_object(rt);
    try bun_xml.define_xml(rt, bun, object.create_plain_object(rt));
    return node_shared.property(rt, bun, "XML");
}

//
// Checks that the JSON of a parsed document is `expected`, as the compact object or as the node
// tree.
//
fn expect_parsed(rt: *Runtime, compact: bool, document: []const u8, expected: []const u8) !void {
    const xml = try make_xml(rt);
    const text = test_runtime.text(rt, document);
    const options = object.create_plain_object(rt);
    try node_shared.set_property(rt, options, "compact", value_module.from_boolean(compact));
    const value = try node_shared.call_method(rt, xml, "parse", &.{ text, options });
    try test_runtime.expect_text(
        rt,
        test_runtime.call(rt, "JSON.stringify", undefined_value, &.{value}),
        expected,
    );
}

//
// Checks that the document stringify writes for the value of some JSON is `expected`.
//
fn expect_written(rt: *Runtime, json: []const u8, space: f64, expected: []const u8) !void {
    const xml = try make_xml(rt);
    const text = test_runtime.text(rt, json);
    const value = try test_runtime.call_value(rt, "JSON.parse", undefined_value, &.{text});
    const written = node_shared.call_method(rt, xml, "stringify", &.{
        value,
        undefined_value,
        test_runtime.number(space),
    });
    try test_runtime.expect_text(rt, test_runtime.outcome_of(rt, written), expected);
}

test "parse makes the compact object of a document" {
    var tested: test_runtime.TestRuntime = undefined;
    tested.init();
    defer tested.deinit();
    const rt = tested.rt;
    try expect_parsed(
        rt,
        true,
        "<a b=\"1\"><c>text</c><c/></a>",
        "{\"a\":{\"@b\":\"1\",\"c\":[\"text\",\"\"]}}",
    );
    try expect_parsed(
        rt,
        true,
        "<a> x <b/><!--c--> y </a>",
        "{\"a\":{\"#text\":\" x  y \",\"b\":\"\"}}",
    );
    try expect_parsed(rt, true, "<a b=\"1\"> </a>", "{\"a\":{\"@b\":\"1\",\"#text\":\" \"}}");
    try expect_parsed(
        rt,
        true,
        "<!DOCTYPE a [<!ENTITY % p \"<!ENTITY e '1'>\">%p;]><a>&e;</a>",
        "{\"a\":\"1\"}",
    );
    try expect_parsed(
        rt,
        true,
        "<!DOCTYPE a [<!ENTITY e \"v\"><!ENTITY f SYSTEM \"f\">]><a>&e;&f;&amp;</a>",
        "{\"a\":\"v&f;&\"}",
    );
}

test "parse makes the node tree of a document" {
    var tested: test_runtime.TestRuntime = undefined;
    tested.init();
    defer tested.deinit();
    const rt = tested.rt;
    try expect_parsed(
        rt,
        false,
        "<!--z--><a b=\"1\"> x <b/><!--c--><?pi da ta?><![CDATA[q]]>r</a>",
        "{\"name\":\"a\",\"attributes\":{\"b\":\"1\"},\"children\":[\" x \"," ++
            "{\"name\":\"b\",\"attributes\":{},\"children\":[]},{\"comment\":\"c\"}," ++
            "{\"target\":\"pi\",\"data\":\"da ta\"},\"qr\"]}",
    );
}

test "parse throws a SyntaxError for a document that is not well formed" {
    var tested: test_runtime.TestRuntime = undefined;
    tested.init();
    defer tested.deinit();
    const rt = tested.rt;
    const xml = try make_xml(rt);
    for ([_][]const u8{ "<a>", "", "<a></b>", "<a/><b/>", "<a>&nope;</a>" }) |document| {
        const text = test_runtime.text(rt, document);
        try test_runtime.expect_thrown(
            rt,
            test_runtime.outcome_of(rt, node_shared.call_method(rt, xml, "parse", &.{text})),
            "SyntaxError",
        );
    }
}

test "stringify writes both shapes" {
    var tested: test_runtime.TestRuntime = undefined;
    tested.init();
    defer tested.deinit();
    const rt = tested.rt;
    try expect_written(
        rt,
        "{\"a\":{\"@b\":1,\"c\":[\"x\",null,\"&<>\"],\"d\":{\"#text\":\"t\"}}}",
        2,
        "<a b=\"1\">\n  <c>x</c>\n  <c/>\n  <c>&amp;&lt;&gt;</c>\n  <d>t</d>\n</a>",
    );
    try expect_written(
        rt,
        "{\"name\":\"a\",\"attributes\":{\"b\":\"\\n\"},\"children\":[\"x\",{\"comment\":\"c\"}]}",
        0,
        "<a b=\"&#xA;\">x<!--c--></a>",
    );
}
