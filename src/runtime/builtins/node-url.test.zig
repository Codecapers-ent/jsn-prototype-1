//
// Tests node-url.zig: the URL, URLSearchParams and URLPattern classes and the
// node:url functions, against a full runtime with the classes made the way the
// globals module makes them.
//

const std = @import("std");
const function = @import("../function.zig");
const node_errors = @import("node-errors.zig");
const node_shared = @import("node-shared.zig");
const node_url = @import("node-url.zig");
const object = @import("../object.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const Runtime = runtime_state.Runtime;
const Value = value_module.Value;
const undefined_value = value_module.undefined_value;

//
// Makes the module state and the three classes, as evaluate_url_globals does, and
// returns the state holding them.
//
fn make_classes(rt: *Runtime) !Value {
    const state = node_shared.make_state(rt);
    node_shared.state_set(rt, state, "urls", try node_shared.make_weak_map(rt));
    node_shared.state_set(rt, state, "params", try node_shared.make_weak_map(rt));
    node_shared.state_set(rt, state, "patterns", try node_shared.make_weak_map(rt));
    node_shared.state_set(rt, state, "objectUrls", node_shared.make_array(rt));
    node_shared.state_set(rt, state, "objectUrlCount", value_module.from_number(0));
    const errors_state = try node_errors.create_errors(rt);
    for ([_][]const u8{ "ERR_INVALID_ARG_TYPE", "ERR_MISSING_ARGS" }) |name| {
        const constructor = try node_shared.state_get(rt, errors_state, name);
        node_shared.state_set(rt, state, name, constructor);
    }
    const params_class = try node_url.create_params_class(rt, state);
    node_shared.state_set(rt, state, "URLSearchParams", params_class);
    const url_class = try node_url.create_url_class(rt, state);
    node_shared.state_set(rt, state, "URL", url_class);
    const pattern_class = try node_url.create_pattern_class(rt, state);
    node_shared.state_set(rt, state, "URLPattern", pattern_class);
    return state;
}

//
// Returns property `name` of `target`.
//
fn property(rt: *Runtime, target: Value, name: []const u8) !Value {
    return node_shared.property(rt, target, name);
}

//
// Checks that `value` is a string with the Latin-1 text `expected`.
//
fn expect_text(rt: *Runtime, value: Value, expected: []const u8) !void {
    try testing.expect(value_module.is_string(value));
    try testing.expect(string.equals_latin1(rt, value, expected));
}

//
// Constructs a URL from text.
//
fn make_url(rt: *Runtime, state: Value, text: []const u8) !Value {
    const class = try node_shared.state_get(rt, state, "URL");
    const input = node_shared.text_value(rt, text);
    return function.construct(rt, class, &.{input}, class);
}

test "URL class parts and setters" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_classes(rt);
    const url = try make_url(rt, state, "https://user:pw@example.com:8080/a/b?x=1#frag");
    try expect_text(
        rt,
        try property(rt, url, "href"),
        "https://user:pw@example.com:8080/a/b?x=1#frag",
    );
    try expect_text(rt, try property(rt, url, "origin"), "https://example.com:8080");
    try expect_text(rt, try property(rt, url, "protocol"), "https:");
    try expect_text(rt, try property(rt, url, "host"), "example.com:8080");
    try expect_text(rt, try property(rt, url, "pathname"), "/a/b");
    try expect_text(rt, try property(rt, url, "search"), "?x=1");
    try expect_text(rt, try property(rt, url, "hash"), "#frag");
    try node_shared.set_property(rt, url, "pathname", node_shared.text_value(rt, "/c d"));
    try expect_text(rt, try property(rt, url, "pathname"), "/c%20d");
    const params = try property(rt, url, "searchParams");
    try testing.expectEqual(params, try property(rt, url, "searchParams"));
    const append = try property(rt, params, "append");
    _ = try function.call(
        rt,
        append,
        params,
        &.{ node_shared.text_value(rt, "y"), node_shared.text_value(rt, "2") },
    );
    try expect_text(rt, try property(rt, url, "search"), "?x=1&y=2");
}

test "URL constructor errors and statics" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_classes(rt);
    const class = try node_shared.state_get(rt, state, "URL");
    const bad = test_runtime.outcome_of(
        rt,
        function.construct(rt, class, &.{node_shared.text_value(rt, "::")}, class),
    );
    try testing.expect(bad == .thrown);
    try expect_text(rt, try property(rt, bad.thrown, "code"), "ERR_INVALID_URL");
    try expect_text(rt, try property(rt, bad.thrown, "input"), "::");
    const can_parse = try property(rt, class, "canParse");
    const yes = try function.call(
        rt,
        can_parse,
        class,
        &.{node_shared.text_value(rt, "https://example.com")},
    );
    try testing.expectEqual(value_module.true_value, yes);
    const no = try function.call(rt, can_parse, class, &.{node_shared.text_value(rt, "::")});
    try testing.expectEqual(value_module.false_value, no);
    const parse = try property(rt, class, "parse");
    const none = try function.call(rt, parse, class, &.{node_shared.text_value(rt, "::")});
    try testing.expectEqual(value_module.null_value, none);
}

test "URLSearchParams methods" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_classes(rt);
    const class = try node_shared.state_get(rt, state, "URLSearchParams");
    const params = try function.construct(
        rt,
        class,
        &.{node_shared.text_value(rt, "a=1&b&a=2")},
        class,
    );
    const size = try property(rt, params, "size");
    try testing.expectEqual(@as(f64, 3), value_module.to_number_unchecked(size));
    const to_string = try property(rt, params, "toString");
    try expect_text(
        rt,
        try function.call(rt, to_string, params, &.{}),
        "a=1&b=&a=2",
    );
    const get = try property(rt, params, "get");
    try expect_text(
        rt,
        try function.call(rt, get, params, &.{node_shared.text_value(rt, "a")}),
        "1",
    );
    const missing = try function.call(rt, get, params, &.{node_shared.text_value(rt, "z")});
    try testing.expectEqual(value_module.null_value, missing);
    const sort = try property(rt, params, "sort");
    _ = try function.call(rt, sort, params, &.{});
    try expect_text(
        rt,
        try function.call(rt, to_string, params, &.{}),
        "a=1&a=2&b=",
    );
    const entries = try property(rt, params, "entries");
    const iterator = try function.call(rt, entries, params, &.{});
    const next = try property(rt, iterator, "next");
    const first = try function.call(rt, next, iterator, &.{});
    const pair = try property(rt, first, "value");
    try expect_text(rt, try node_shared.array_at(rt, pair, 0), "a");
    try testing.expectEqual(value_module.false_value, try property(rt, first, "done"));
}

test "URLPattern test and exec" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_classes(rt);
    const class = try node_shared.state_get(rt, state, "URLPattern");
    const init = object.create_plain_object(rt);
    node_shared.define_data(
        rt,
        init,
        "pathname",
        node_shared.text_value(rt, "/books/:id"),
        @import("../property-table.zig").attribute.default_data,
    );
    const pattern = try function.construct(rt, class, &.{init}, class);
    try expect_text(rt, try property(rt, pattern, "pathname"), "/books/:id");
    const test_method = try property(rt, pattern, "test");
    const matched = try function.call(
        rt,
        test_method,
        pattern,
        &.{node_shared.text_value(rt, "https://example.com/books/42")},
    );
    try testing.expectEqual(value_module.true_value, matched);
    const exec = try property(rt, pattern, "exec");
    const result = try function.call(
        rt,
        exec,
        pattern,
        &.{node_shared.text_value(rt, "https://example.com/books/42")},
    );
    const pathname = try property(rt, result, "pathname");
    const groups = try property(rt, pathname, "groups");
    try expect_text(rt, try property(rt, groups, "id"), "42");
    const none = try function.call(
        rt,
        exec,
        pattern,
        &.{node_shared.text_value(rt, "https://example.com/authors/42")},
    );
    try testing.expectEqual(value_module.null_value, none);
    _ = undefined_value;
}
