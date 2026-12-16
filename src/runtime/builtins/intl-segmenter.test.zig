//
// Tests for intl-segmenter.zig: the Segmenter, its Segments and their iterator, through the
// shared test runtime.
//

const std = @import("std");
const function = @import("../function.zig");
const object = @import("../object.zig");
const runtime_state = @import("../runtime-state.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const Runtime = runtime_state.Runtime;
const Value = value_module.Value;
const testing = std.testing;
const call = test_runtime.call;
const text = test_runtime.text;
const undefined_value = value_module.undefined_value;

fn get(rt: *Runtime, target: Value, name: []const u8) !Value {
    return object.get_property(rt, target, object.key_from_bytes(rt, name));
}

fn word_segmenter(rt: *Runtime) !Value {
    const options = object.create_plain_object(rt);
    try object.set_property(rt, options, object.key_from_bytes(rt, "granularity"), text(rt, "word"));
    return test_runtime.construct(rt, "Intl.Segmenter", &.{ text(rt, "en"), options }).value;
}

test "segment, containing and the iterator split words" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const segmenter = try word_segmenter(rt);
    const resolved = try test_runtime.call_value(rt, "Intl.Segmenter.prototype.resolvedOptions", segmenter, &.{});
    try test_runtime.expect_text(rt, .{ .value = try get(rt, resolved, "granularity") }, "word");
    try test_runtime.expect_text(rt, .{ .value = try get(rt, resolved, "locale") }, "en");
    const segments = try test_runtime.call_value(rt, "Intl.Segmenter.prototype.segment", segmenter, &.{text(rt, "hi there")});
    const containing = try get(rt, segments, "containing");
    const found = try function.call(rt, containing, segments, &.{test_runtime.number(4)});
    try test_runtime.expect_text(rt, .{ .value = try get(rt, found, "segment") }, "there");
    try test_runtime.expect_number(.{ .value = try get(rt, found, "index") }, 3);
    try test_runtime.expect_value(.{ .value = try get(rt, found, "isWordLike") }, value_module.true_value);
    try test_runtime.expect_value(.{ .value = try function.call(rt, containing, segments, &.{test_runtime.number(8)}) }, undefined_value);
    try test_runtime.expect_value(.{ .value = try function.call(rt, containing, segments, &.{test_runtime.number(-1)}) }, undefined_value);

    const iterator_method = try object.get_property(rt, segments, runtime_state.well_known_symbol(rt, .iterator));
    const iterator = try function.call(rt, iterator_method, segments, &.{});
    const next = try get(rt, iterator, "next");
    const first = try function.call(rt, next, iterator, &.{});
    try test_runtime.expect_text(rt, .{ .value = try get(rt, try get(rt, first, "value"), "segment") }, "hi");
    _ = try function.call(rt, next, iterator, &.{});
    const third = try function.call(rt, next, iterator, &.{});
    try test_runtime.expect_value(.{ .value = try get(rt, try get(rt, third, "value"), "isWordLike") }, value_module.true_value);
    const last = try function.call(rt, next, iterator, &.{});
    try test_runtime.expect_value(.{ .value = try get(rt, last, "done") }, value_module.true_value);
}

test "graphemes are the default and have no isWordLike" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const segmenter = test_runtime.construct(rt, "Intl.Segmenter", &.{}).value;
    const segments = try test_runtime.call_value(rt, "Intl.Segmenter.prototype.segment", segmenter, &.{text(rt, "ab")});
    const found = try function.call(rt, try get(rt, segments, "containing"), segments, &.{undefined_value});
    try test_runtime.expect_text(rt, .{ .value = try get(rt, found, "segment") }, "a");
    try test_runtime.expect_value(.{ .value = try get(rt, found, "isWordLike") }, undefined_value);
}

test "bad receivers, bad options and calls without new throw" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const options = object.create_plain_object(rt);
    try object.set_property(rt, options, object.key_from_bytes(rt, "granularity"), text(rt, "line"));
    try test_runtime.expect_thrown(rt, test_runtime.construct(rt, "Intl.Segmenter", &.{ undefined_value, options }), "RangeError");
    try test_runtime.expect_thrown(rt, call(rt, "Intl.Segmenter", undefined_value, &.{}), "TypeError");
    try test_runtime.expect_thrown(rt, call(rt, "Intl.Segmenter.prototype.segment", undefined_value, &.{}), "TypeError");
    const segmenter = test_runtime.construct(rt, "Intl.Segmenter", &.{}).value;
    const segments = try test_runtime.call_value(rt, "Intl.Segmenter.prototype.segment", segmenter, &.{text(rt, "x")});
    try test_runtime.expect_thrown(rt, test_runtime.outcome_of(rt, function.call(rt, try get(rt, segments, "containing"), segmenter, &.{})), "TypeError");
    const iterator_method = try object.get_property(rt, segments, runtime_state.well_known_symbol(rt, .iterator));
    try test_runtime.expect_thrown(rt, test_runtime.outcome_of(rt, function.call(rt, iterator_method, segmenter, &.{})), "TypeError");
    const iterator = try function.call(rt, iterator_method, segments, &.{});
    try test_runtime.expect_thrown(rt, test_runtime.outcome_of(rt, function.call(rt, try get(rt, iterator, "next"), segments, &.{})), "TypeError");
}
