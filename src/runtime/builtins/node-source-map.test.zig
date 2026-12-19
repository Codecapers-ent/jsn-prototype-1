//
// Tests node-source-map.zig: decoding a payload's mappings, findEntry and findOrigin, the
// accessors and the errors node's SourceMap gives.
//

const std = @import("std");
const define = @import("define.zig");
const function = @import("../function.zig");
const node_modules_test = @import("node-modules.test.zig");
const node_shared = @import("node-shared.zig");
const node_source_map = @import("node-source-map.zig");
const object = @import("../object.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const Runtime = runtime_state.Runtime;
const Value = value_module.Value;

fn text(rt: *Runtime, bytes: []const u8) Value {
    return string.string_from_latin1(rt, bytes);
}

fn get(rt: *Runtime, target: Value, name: []const u8) !Value {
    return object.get_property(rt, target, define.key_of(rt, name));
}

fn set(rt: *Runtime, target: Value, name: []const u8, value: Value) !void {
    try object.set_property(rt, target, define.key_of(rt, name), value);
}

fn list(rt: *Runtime, values: []const Value) !Value {
    const made = node_shared.make_array(rt);
    for (values) |value| {
        _ = try node_shared.array_push(rt, made, value);
    }
    return made;
}

fn number(value: f64) Value {
    return value_module.from_number(value);
}

fn expect_number(value: Value, expected: f64) !void {
    try testing.expect(value_module.is_number(value));
    try testing.expectEqual(expected, value_module.to_number_unchecked(value));
}

test "a SourceMap decodes its mappings and finds entries and origins" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const class = modules.export_of("node:module", "SourceMap");
    const payload = object.create_plain_object(rt);
    try set(rt, payload, "version", number(3));
    try set(rt, payload, "sources", try list(rt, &.{ text(rt, "a.js"), text(rt, "b.js") }));
    try set(rt, payload, "sourcesContent", try list(rt, &.{ text(rt, "x"), value_module.null_value }));
    try set(rt, payload, "names", try list(rt, &.{ text(rt, "foo"), text(rt, "bar") }));
    try set(rt, payload, "mappings", text(rt, "AAAA,SAASA;;IACC,CAAC,EAAE;ACAH,GAAGC"));
    const options = object.create_plain_object(rt);
    try set(rt, options, "lineLengths", try list(rt, &.{ number(10), number(0) }));
    const map = try function.construct(rt, class, &.{ payload, options }, class);
    const copied = try get(rt, map, "payload");
    try testing.expect(copied != payload);
    try testing.expect(try get(rt, copied, "sources") != try get(rt, payload, "sources"));
    const lengths = try get(rt, map, "lineLengths");
    try testing.expect(object.is_array(lengths));

    const find_entry = try get(rt, map, "findEntry");
    const at_name = try function.call(rt, find_entry, map, &.{ number(0), number(9) });
    try expect_number(try get(rt, at_name, "generatedColumn"), 9);
    try testing.expect(string.equals_latin1(rt, try get(rt, at_name, "name"), "foo"));
    const later = try function.call(rt, find_entry, map, &.{ number(3), number(3) });
    try testing.expect(string.equals_latin1(rt, try get(rt, later, "originalSource"), "b.js"));
    const before = try function.call(rt, find_entry, map, &.{ number(-1), number(0) });
    try testing.expectEqual(value_module.undefined_value, try get(rt, before, "generatedLine"));
    const by_text = try function.call(rt, find_entry, map, &.{ text(rt, "2"), text(rt, "5") });
    try testing.expect(value_module.is_object(by_text));

    const find_origin = try get(rt, map, "findOrigin");
    const origin = try function.call(rt, find_origin, map, &.{ number(1), number(10) });
    try expect_number(try get(rt, origin, "lineNumber"), 1);
    try expect_number(try get(rt, origin, "columnNumber"), 10);
    const nowhere = try function.call(rt, find_origin, map, &.{ number(0), number(0) });
    try testing.expectEqual(value_module.undefined_value, try get(rt, nowhere, "fileName"));

    const sections = object.create_plain_object(rt);
    const section = object.create_plain_object(rt);
    const offset = object.create_plain_object(rt);
    try set(rt, offset, "line", number(5));
    try set(rt, offset, "column", number(2));
    const inner = object.create_plain_object(rt);
    try set(rt, inner, "sources", try list(rt, &.{text(rt, "s.js")}));
    try set(rt, inner, "mappings", text(rt, "AAAA,CAAC;AACA"));
    try set(rt, section, "offset", offset);
    try set(rt, section, "map", inner);
    try set(rt, sections, "sections", try list(rt, &.{section}));
    const sectioned = try function.construct(rt, class, &.{sections}, class);
    const in_section = try function.call(rt, find_entry, sectioned, &.{ number(5), number(3) });
    try expect_number(try get(rt, in_section, "generatedLine"), 5);
    try testing.expectEqual(value_module.undefined_value, try get(rt, sectioned, "lineLengths"));

    const empty = object.create_plain_object(rt);
    try set(rt, empty, "sources", node_shared.make_array(rt));
    try set(rt, empty, "mappings", text(rt, ""));
    const nothing = try function.construct(rt, class, &.{empty}, class);
    const none = try function.call(rt, find_entry, nothing, &.{ number(0), number(0) });
    try testing.expectEqual(value_module.undefined_value, try get(rt, none, "generatedLine"));

    const odd = object.create_plain_object(rt);
    try set(rt, odd, "sources", try list(rt, &.{text(rt, "q")}));
    try set(rt, odd, "mappings", try list(rt, &.{text(rt, "AAAA")}));
    _ = try function.construct(rt, class, &.{odd}, class);
    const wide = object.create_plain_object(rt);
    try set(rt, wide, "sources", node_shared.make_array(rt));
    try set(rt, wide, "mappings", string.string_from_wtf8(rt, "A\u{1234},gggggg,+/+/+/C,Z,f,**"));
    _ = try function.construct(rt, class, &.{wide}, class);

    try testing.expect(test_runtime.outcome_of(rt, function.construct(rt, class, &.{ payload, value_module.null_value }, class)) == .thrown);
    try testing.expect(test_runtime.outcome_of(rt, function.construct(rt, class, &.{number(5)}, class)) == .thrown);
    try testing.expect(test_runtime.outcome_of(rt, function.call(rt, class, value_module.undefined_value, &.{payload})) == .thrown);
    const plain = object.create_plain_object(rt);
    try testing.expect(test_runtime.outcome_of(rt, function.call(rt, find_entry, plain, &.{})) == .thrown);
    try testing.expect(test_runtime.outcome_of(rt, function.construct(rt, class, &.{plain}, class)) == .thrown);
    const find_source_map = modules.export_of("node:module", "findSourceMap");
    try testing.expectEqual(
        value_module.undefined_value,
        try function.call(rt, find_source_map, value_module.undefined_value, &.{text(rt, "/x.js")}),
    );
    try testing.expectEqual(@as(i32, -2147483648), node_source_map.to_int32(2147483648.0));
    try testing.expectEqual(@as(i32, 0), node_source_map.to_int32(std.math.nan(f64)));
}
