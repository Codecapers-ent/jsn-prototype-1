//
// Tests node-url.zig: the URL, URLSearchParams and URLPattern classes and the
// node:url functions, against a full runtime with the classes made the way the
// globals module makes them.
//

const std = @import("std");
const define = @import("define.zig");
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
    for ([_][]const u8{ "ERR_INVALID_ARG_TYPE", "ERR_INVALID_ARG_VALUE", "ERR_MISSING_ARGS" }) |name| {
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

//
// The tests below drive node:url through the native module harness, as a compiled
// program importing the module does, rather than through the class makers above.
//
const node_modules_test = @import("node-modules.test.zig");

//
// Returns property `name` of `target` for the module tests.
//
fn mod_prop(rt: *Runtime, target: Value, name: []const u8) !Value {
    return node_shared.property(rt, target, name);
}

//
// Returns a string value for Latin-1 text for the module tests.
//
fn mod_text(rt: *Runtime, bytes: []const u8) Value {
    return test_runtime.text(rt, bytes);
}

//
// Checks that `value` is a string with the Latin-1 text `expected`.
//
fn mod_expect_text(rt: *Runtime, value: Value, expected: []const u8) !void {
    try testing.expect(value_module.is_string(value));
    try testing.expect(string.equals_latin1(rt, value, expected));
}

//
// Checks that `outcome` returned a string with the Latin-1 text `expected`.
//
fn mod_expect_outcome_text(
    rt: *Runtime,
    outcome: test_runtime.Outcome,
    expected: []const u8,
) !void {
    try testing.expect(outcome == .value);
    try mod_expect_text(rt, outcome.value, expected);
}

//
// Calls method `name` of `target` and returns its outcome.
//
fn mod_call(
    rt: *Runtime,
    target: Value,
    name: []const u8,
    arguments: []const Value,
) test_runtime.Outcome {
    return test_runtime.outcome_of(rt, node_shared.call_method(rt, target, name, arguments));
}

//
// Checks that `outcome` threw an error whose name is `name` and whose code is
// `code`, when a code is given.
//
fn mod_expect_thrown(
    rt: *Runtime,
    outcome: test_runtime.Outcome,
    name: []const u8,
    code: ?[]const u8,
) !void {
    try testing.expect(outcome == .thrown);
    try mod_expect_text(rt, try mod_prop(rt, outcome.thrown, "name"), name);
    if (code) |expected| {
        try mod_expect_text(rt, try mod_prop(rt, outcome.thrown, "code"), expected);
    }
}

//
// Constructs an instance of `class` with `arguments` and returns its outcome.
//
fn mod_construct(
    rt: *Runtime,
    class: Value,
    arguments: []const Value,
) test_runtime.Outcome {
    return test_runtime.outcome_of(rt, function.construct(rt, class, arguments, class));
}

test "node:url default export holds the classes and functions" {
    //
    // The default export holds URL, URLPattern and URLSearchParams and the seven
    // module functions, each the same value as its named export, with node's names
    // and lengths, and the classes are the globals of the same names.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const url_module = modules.export_of("node:url", "default");
    try testing.expect(value_module.is_object(url_module));
    const entries = [_]struct { name: []const u8, length: f64 }{
        .{ .name = "URL", .length = 1 },
        .{ .name = "URLPattern", .length = 0 },
        .{ .name = "URLSearchParams", .length = 0 },
        .{ .name = "domainToASCII", .length = 1 },
        .{ .name = "domainToUnicode", .length = 1 },
        .{ .name = "pathToFileURL", .length = 2 },
        .{ .name = "fileURLToPath", .length = 1 },
        .{ .name = "fileURLToPathBuffer", .length = 1 },
        .{ .name = "format", .length = 2 },
        .{ .name = "urlToHttpOptions", .length = 1 },
    };
    for (entries) |entry| {
        const held = try mod_prop(rt, url_module, entry.name);
        try testing.expectEqual(modules.export_of("node:url", entry.name), held);
        try testing.expect(object.is_callable(held));
        try mod_expect_text(rt, try mod_prop(rt, held, "name"), entry.name);
        const length = try mod_prop(rt, held, "length");
        try testing.expectEqual(entry.length, value_module.to_number_unchecked(length));
    }
    for ([_][]const u8{ "URL", "URLPattern", "URLSearchParams" }) |name| {
        try testing.expectEqual(try mod_prop(rt, url_module, name), test_runtime.lookup(rt, name));
    }
}

test "URL parts, setters and invalid setter values through node:url" {
    //
    // A URL with every part reads back each part, each setter rewrites the href as
    // node rewrites it, clearing search and hash empties them, and a setter value
    // node refuses leaves the URL as it was.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const url_class = modules.export_of("node:url", "URL");
    const input = "https://user:pass@EXAMPLE.com:8080/a/b?x=1&x=2#frag";
    const made = try function.construct(rt, url_class, &.{mod_text(rt, input)}, url_class);
    const parts = [_][2][]const u8{
        .{ "href", "https://user:pass@example.com:8080/a/b?x=1&x=2#frag" },
        .{ "origin", "https://example.com:8080" },
        .{ "protocol", "https:" },
        .{ "username", "user" },
        .{ "password", "pass" },
        .{ "host", "example.com:8080" },
        .{ "hostname", "example.com" },
        .{ "port", "8080" },
        .{ "pathname", "/a/b" },
        .{ "search", "?x=1&x=2" },
        .{ "hash", "#frag" },
    };
    for (parts) |part| {
        try mod_expect_text(rt, try mod_prop(rt, made, part[0]), part[1]);
    }
    try mod_expect_outcome_text(rt, mod_call(rt, made, "toString", &.{}), parts[0][1]);
    try mod_expect_outcome_text(rt, mod_call(rt, made, "toJSON", &.{}), parts[0][1]);
    const setters = [_][3][]const u8{
        .{ "protocol", "http:", "http://user:pass@example.com:8080/a/b?x=1&x=2#frag" },
        .{ "username", "u2", "http://u2:pass@example.com:8080/a/b?x=1&x=2#frag" },
        .{ "password", "p2", "http://u2:p2@example.com:8080/a/b?x=1&x=2#frag" },
        .{ "host", "other.com:90", "http://u2:p2@other.com:90/a/b?x=1&x=2#frag" },
        .{ "hostname", "third.com", "http://u2:p2@third.com:90/a/b?x=1&x=2#frag" },
        .{ "port", "1234", "http://u2:p2@third.com:1234/a/b?x=1&x=2#frag" },
        .{ "pathname", "/x y", "http://u2:p2@third.com:1234/x%20y?x=1&x=2#frag" },
        .{ "search", "?a=b c", "http://u2:p2@third.com:1234/x%20y?a=b%20c#frag" },
        .{ "hash", "#h h", "http://u2:p2@third.com:1234/x%20y?a=b%20c#h%20h" },
        .{ "href", "https://final.com/z", "https://final.com/z" },
    };
    for (setters) |setter| {
        try node_shared.set_property(rt, made, setter[0], mod_text(rt, setter[1]));
        try mod_expect_text(rt, try mod_prop(rt, made, "href"), setter[2]);
    }
    for ([_][2][]const u8{ .{ "port", "99999" }, .{ "protocol", "::" } }) |bad| {
        try node_shared.set_property(rt, made, bad[0], mod_text(rt, bad[1]));
        try mod_expect_text(rt, try mod_prop(rt, made, "href"), "https://final.com/z");
    }
    try node_shared.set_property(rt, made, "search", mod_text(rt, "?q=1"));
    try node_shared.set_property(rt, made, "hash", mod_text(rt, "#h"));
    try node_shared.set_property(rt, made, "search", mod_text(rt, ""));
    try node_shared.set_property(rt, made, "hash", mod_text(rt, ""));
    try mod_expect_text(rt, try mod_prop(rt, made, "href"), "https://final.com/z");
    try mod_expect_text(rt, try mod_prop(rt, made, "search"), "");
    try mod_expect_text(rt, try mod_prop(rt, made, "hash"), "");
    const relative = try function.construct(rt, url_class, &.{
        mod_text(rt, "/rel?q=1"),
        mod_text(rt, "https://example.com/a/b"),
    }, url_class);
    try mod_expect_text(rt, try mod_prop(rt, relative, "href"), "https://example.com/rel?q=1");
    const file_url = try function.construct(
        rt,
        url_class,
        &.{mod_text(rt, "file:///tmp/a%20b.txt")},
        url_class,
    );
    try mod_expect_text(rt, try mod_prop(rt, file_url, "origin"), "null");
    try mod_expect_text(rt, try mod_prop(rt, file_url, "pathname"), "/tmp/a%20b.txt");
    const params = try mod_prop(rt, made, "searchParams");
    const params_class = modules.export_of("node:url", "URLSearchParams");
    const prototype = try mod_prop(rt, params_class, "prototype");
    try testing.expectEqual(prototype, try object.get_prototype_of(rt, params));
}

test "URL canParse, parse and constructor errors through node:url" {
    //
    // canParse gives true and false with and without a base, parse gives a URL or
    // null, and the constructor throws node's coded TypeErrors for a missing
    // argument, an unparseable input and a call without new.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const url_class = modules.export_of("node:url", "URL");
    const can_parse = try mod_prop(rt, url_class, "canParse");
    const cases = [_]struct { args: []const []const u8, expected: Value }{
        .{ .args = &.{"https://e.com"}, .expected = value_module.true_value },
        .{ .args = &.{"nope"}, .expected = value_module.false_value },
        .{ .args = &.{ "/r", "https://e.com" }, .expected = value_module.true_value },
        .{ .args = &.{"/r"}, .expected = value_module.false_value },
        .{ .args = &.{"::"}, .expected = value_module.false_value },
    };
    for (cases) |case| {
        var arguments: [2]Value = undefined;
        for (case.args, 0..) |arg, index| {
            arguments[index] = mod_text(rt, arg);
        }
        const answer = try function.call(
            rt,
            can_parse,
            url_class,
            arguments[0..case.args.len],
        );
        try testing.expectEqual(case.expected, answer);
    }
    const parse = try mod_prop(rt, url_class, "parse");
    const parsed = try function.call(rt, parse, url_class, &.{mod_text(rt, "https://e.com/a")});
    try mod_expect_text(rt, try mod_prop(rt, parsed, "href"), "https://e.com/a");
    const unparsed = try function.call(rt, parse, url_class, &.{mod_text(rt, "::")});
    try testing.expectEqual(value_module.null_value, unparsed);
    try mod_expect_thrown(
        rt,
        mod_construct(rt, url_class, &.{mod_text(rt, "nope")}),
        "TypeError",
        "ERR_INVALID_URL",
    );
    try mod_expect_thrown(rt, mod_construct(rt, url_class, &.{}), "TypeError", "ERR_MISSING_ARGS");
    const called = test_runtime.outcome_of(
        rt,
        function.call(rt, url_class, undefined_value, &.{mod_text(rt, "https://e.com")}),
    );
    try mod_expect_thrown(rt, called, "TypeError", null);
    const bad_base = mod_construct(rt, url_class, &.{
        mod_text(rt, "/r"),
        mod_text(rt, "not a url"),
    });
    try mod_expect_thrown(rt, bad_base, "TypeError", "ERR_INVALID_URL");
}

test "URLSearchParams through node:url" {
    //
    // Parsing, get, getAll, has with and without a value, append, set, delete with
    // and without a value, sort, size, the iterators and toString follow node, for
    // string, sequence, record and empty inputs, and a URL's searchParams stays in
    // step with its href in both directions.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const params_class = modules.export_of("node:url", "URLSearchParams");
    const made = try function.construct(
        rt,
        params_class,
        &.{mod_text(rt, "a=1&b=two+words&a=3&c")},
        params_class,
    );
    try mod_expect_outcome_text(rt, mod_call(rt, made, "toString", &.{}), "a=1&b=two+words&a=3&c=");
    try mod_expect_outcome_text(rt, mod_call(rt, made, "get", &.{mod_text(rt, "a")}), "1");
    const all = mod_call(rt, made, "getAll", &.{mod_text(rt, "a")});
    try testing.expect(all == .value);
    try testing.expectEqual(@as(u64, 2), try node_shared.array_length(rt, all.value));
    try mod_expect_text(rt, try node_shared.array_at(rt, all.value, 0), "1");
    try mod_expect_text(rt, try node_shared.array_at(rt, all.value, 1), "3");
    const missing = mod_call(rt, made, "get", &.{mod_text(rt, "zzz")});
    try testing.expectEqual(value_module.null_value, missing.value);
    const has_cases = [_]struct { args: []const []const u8, expected: Value }{
        .{ .args = &.{"c"}, .expected = value_module.true_value },
        .{ .args = &.{ "a", "1" }, .expected = value_module.true_value },
        .{ .args = &.{ "a", "9" }, .expected = value_module.false_value },
        .{ .args = &.{"zzz"}, .expected = value_module.false_value },
    };
    for (has_cases) |case| {
        var arguments: [2]Value = undefined;
        for (case.args, 0..) |arg, index| {
            arguments[index] = mod_text(rt, arg);
        }
        const answer = mod_call(rt, made, "has", arguments[0..case.args.len]);
        try testing.expectEqual(case.expected, answer.value);
    }
    try testing.expectEqual(
        @as(f64, 4),
        value_module.to_number_unchecked(try mod_prop(rt, made, "size")),
    );
    _ = mod_call(rt, made, "append", &.{ mod_text(rt, "d"), mod_text(rt, "4") });
    _ = mod_call(rt, made, "set", &.{ mod_text(rt, "a"), mod_text(rt, "9") });
    try mod_expect_outcome_text(rt, mod_call(rt, made, "toString", &.{}), "a=9&b=two+words&c=&d=4");
    _ = mod_call(rt, made, "delete", &.{mod_text(rt, "b")});
    _ = mod_call(rt, made, "delete", &.{ mod_text(rt, "a"), mod_text(rt, "9") });
    try mod_expect_outcome_text(rt, mod_call(rt, made, "toString", &.{}), "c=&d=4");
    try testing.expectEqual(
        @as(f64, 2),
        value_module.to_number_unchecked(try mod_prop(rt, made, "size")),
    );
    const unsorted = try function.construct(
        rt,
        params_class,
        &.{mod_text(rt, "b=2&a=1&b=1")},
        params_class,
    );
    _ = mod_call(rt, unsorted, "sort", &.{});
    try mod_expect_outcome_text(rt, mod_call(rt, unsorted, "toString", &.{}), "a=1&b=2&b=1");
    for ([_][]const u8{ "keys", "values", "entries" }) |name| {
        const iterator = mod_call(rt, made, name, &.{});
        try testing.expect(iterator == .value);
        const first = mod_call(rt, iterator.value, "next", &.{});
        try testing.expect(first == .value);
        try testing.expectEqual(value_module.false_value, try mod_prop(rt, first.value, "done"));
    }
    const keys = mod_call(rt, made, "keys", &.{});
    const first_key = mod_call(rt, keys.value, "next", &.{});
    try mod_expect_text(rt, try mod_prop(rt, first_key.value, "value"), "c");
    const pair = try test_runtime.call_value(rt, "JSON.parse", undefined_value, &.{
        mod_text(rt, "[[\"k\",\"v\"],[\"k2\",\"v2\"]]"),
    });
    const from_pairs = try function.construct(rt, params_class, &.{pair}, params_class);
    try mod_expect_outcome_text(rt, mod_call(rt, from_pairs, "toString", &.{}), "k=v&k2=v2");
    const record = try test_runtime.call_value(rt, "JSON.parse", undefined_value, &.{
        mod_text(rt, "{\"k\":\"v\",\"n\":5}"),
    });
    const from_record = try function.construct(rt, params_class, &.{record}, params_class);
    try mod_expect_outcome_text(rt, mod_call(rt, from_record, "toString", &.{}), "k=v&n=5");
    const empty = try function.construct(rt, params_class, &.{}, params_class);
    try mod_expect_outcome_text(rt, mod_call(rt, empty, "toString", &.{}), "");
    try testing.expectEqual(
        @as(f64, 0),
        value_module.to_number_unchecked(try mod_prop(rt, empty, "size")),
    );
    const queried = try function.construct(
        rt,
        params_class,
        &.{mod_text(rt, "?a=1")},
        params_class,
    );
    try mod_expect_outcome_text(rt, mod_call(rt, queried, "toString", &.{}), "a=1");
    const encoded = try function.construct(rt, params_class, &.{}, params_class);
    _ = mod_call(rt, encoded, "append", &.{ mod_text(rt, "a b"), mod_text(rt, "c&d=e") });
    try mod_expect_outcome_text(rt, mod_call(rt, encoded, "toString", &.{}), "a+b=c%26d%3De");
    const url_class = modules.export_of("node:url", "URL");
    const owner = try function.construct(
        rt,
        url_class,
        &.{mod_text(rt, "https://e.com/?a=1")},
        url_class,
    );
    const owned = try mod_prop(rt, owner, "searchParams");
    _ = mod_call(rt, owned, "append", &.{ mod_text(rt, "b"), mod_text(rt, "2") });
    try mod_expect_text(rt, try mod_prop(rt, owner, "href"), "https://e.com/?a=1&b=2");
    try node_shared.set_property(rt, owner, "search", mod_text(rt, "?z=9"));
    try mod_expect_outcome_text(rt, mod_call(rt, owned, "toString", &.{}), "z=9");
    const detached = test_runtime.outcome_of(rt, function.call(
        rt,
        params_class,
        undefined_value,
        &.{mod_text(rt, "a=1")},
    ));
    try mod_expect_thrown(rt, detached, "TypeError", null);
}

test "domain, file URL and format functions through node:url" {
    //
    // domainToASCII and domainToUnicode convert in both directions, pathToFileURL
    // and fileURLToPath round-trip an escaped path away from Windows, where a
    // file URL with no drive letter and no host is refused, the windows option
    // gives the drive and UNC forms, fileURLToPathBuffer gives a Buffer of the
    // path, format gives the href for a URL, a string and an options object, and
    // urlToHttpOptions gives node's fields, with node's coded errors for the
    // inputs node refuses.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const url_module = modules.export_of("node:url", "default");
    const to_ascii = try mod_prop(rt, url_module, "domainToASCII");
    const ascii = test_runtime.outcome_of(rt, function.call(
        rt,
        to_ascii,
        undefined_value,
        &.{mod_text(rt, "EXAMPLE.COM")},
    ));
    try mod_expect_outcome_text(rt, ascii, "example.com");
    const empty_ascii = test_runtime.outcome_of(rt, function.call(
        rt,
        to_ascii,
        undefined_value,
        &.{mod_text(rt, "")},
    ));
    try mod_expect_outcome_text(rt, empty_ascii, "");
    const puny = test_runtime.outcome_of(rt, function.call(
        rt,
        to_ascii,
        undefined_value,
        &.{mod_text(rt, "m\xfcnchen.de")},
    ));
    try mod_expect_outcome_text(rt, puny, "xn--mnchen-3ya.de");
    const to_unicode = try mod_prop(rt, url_module, "domainToUnicode");
    const unicode = test_runtime.outcome_of(rt, function.call(
        rt,
        to_unicode,
        undefined_value,
        &.{mod_text(rt, "example.com")},
    ));
    try mod_expect_outcome_text(rt, unicode, "example.com");
    const decoded = test_runtime.outcome_of(rt, function.call(
        rt,
        to_unicode,
        undefined_value,
        &.{mod_text(rt, "xn--mnchen-3ya.de")},
    ));
    try mod_expect_outcome_text(rt, decoded, "m\xfcnchen.de");
    const path_to_file = try mod_prop(rt, url_module, "pathToFileURL");
    const file_url = try function.call(
        rt,
        path_to_file,
        undefined_value,
        &.{ mod_text(rt, "/tmp/a b.txt"), try path_options(rt, false) },
    );
    try mod_expect_text(rt, try mod_prop(rt, file_url, "href"), "file:///tmp/a%20b.txt");
    const file_to_path = try mod_prop(rt, url_module, "fileURLToPath");
    const back = test_runtime.outcome_of(rt, function.call(
        rt,
        file_to_path,
        undefined_value,
        &.{mod_text(rt, "file:///tmp/a%20b.txt")},
    ));
    const back_url = test_runtime.outcome_of(rt, function.call(
        rt,
        file_to_path,
        undefined_value,
        &.{file_url},
    ));
    const to_buffer = try mod_prop(rt, url_module, "fileURLToPathBuffer");
    var buffer_input = mod_text(rt, "file:///tmp/a.txt");
    var buffer_text: []const u8 = "/tmp/a.txt";
    if (rt.platform.os == .windows) {
        // A file URL with no drive letter and no host names no absolute
        // Windows path, so node refuses it there, in both forms above.
        try mod_expect_thrown(rt, back, "TypeError", "ERR_INVALID_FILE_URL_PATH");
        try mod_expect_thrown(rt, back_url, "TypeError", "ERR_INVALID_FILE_URL_PATH");
        buffer_input = mod_text(rt, "file:///C:/tmp/a.txt");
        buffer_text = "C:\\tmp\\a.txt";
    } else {
        try mod_expect_outcome_text(rt, back, "/tmp/a b.txt");
        try mod_expect_outcome_text(rt, back_url, "/tmp/a b.txt");
    }
    const buffer = try function.call(
        rt,
        to_buffer,
        undefined_value,
        &.{buffer_input},
    );
    try testing.expect(value_module.is_object(buffer));
    const buffer_class = modules.export_of("node:buffer", "Buffer");
    const is_buffer = try mod_prop(rt, buffer_class, "isBuffer");
    const checked = try function.call(rt, is_buffer, buffer_class, &.{buffer});
    try testing.expectEqual(value_module.true_value, checked);
    try mod_expect_outcome_text(
        rt,
        mod_call(rt, buffer, "toString", &.{}),
        buffer_text,
    );
    // The windows option gives the Windows forms on every system: a drive
    // path and a UNC path convert, and a path with no drive letter and no
    // host is refused.
    const windows_options = try test_runtime.call_value(rt, "JSON.parse", undefined_value, &.{
        mod_text(rt, "{\"windows\":true}"),
    });
    const drive_path = test_runtime.outcome_of(rt, function.call(
        rt,
        file_to_path,
        undefined_value,
        &.{ mod_text(rt, "file:///C:/tmp/a.txt"), windows_options },
    ));
    try mod_expect_outcome_text(rt, drive_path, "C:\\tmp\\a.txt");
    const unc_path = test_runtime.outcome_of(rt, function.call(
        rt,
        file_to_path,
        undefined_value,
        &.{ mod_text(rt, "file://server/share/a.txt"), windows_options },
    ));
    try mod_expect_outcome_text(rt, unc_path, "\\\\server\\share\\a.txt");
    const rooted_path = test_runtime.outcome_of(rt, function.call(
        rt,
        file_to_path,
        undefined_value,
        &.{ mod_text(rt, "file:///tmp/a.txt"), windows_options },
    ));
    try mod_expect_thrown(rt, rooted_path, "TypeError", "ERR_INVALID_FILE_URL_PATH");
    // Escapes that are not UTF-8 are malformed to fileURLToPath and bytes to
    // fileURLToPathBuffer.
    const bad_escape = mod_text(rt, "file:///C:/tmp/%E0%A4%A");
    const malformed = test_runtime.outcome_of(rt, function.call(rt, file_to_path, undefined_value, &.{ bad_escape, windows_options }));
    try mod_expect_thrown(rt, malformed, "URIError", null);
    const bytes = try function.call(rt, to_buffer, undefined_value, &.{ bad_escape, windows_options });
    try mod_expect_outcome_text(rt, mod_call(rt, bytes, "toString", &.{mod_text(rt, "latin1")}), "C:\\tmp\\\xE0\xA4%A");
    // pathToFileURL under the windows option writes one slash before the
    // drive letter and a UNC host as the URL's host.
    const drive_url = try function.call(
        rt,
        path_to_file,
        undefined_value,
        &.{ mod_text(rt, "C:\\tmp\\a b.txt"), windows_options },
    );
    try mod_expect_text(
        rt,
        try mod_prop(rt, drive_url, "href"),
        "file:///C:/tmp/a%20b.txt",
    );
    const unc_url = try function.call(
        rt,
        path_to_file,
        undefined_value,
        &.{ mod_text(rt, "\\\\server\\share\\a.txt"), windows_options },
    );
    try mod_expect_text(
        rt,
        try mod_prop(rt, unc_url, "href"),
        "file://server/share/a.txt",
    );
    const format = try mod_prop(rt, url_module, "format");
    const url_class = modules.export_of("node:url", "URL");
    const made = try function.construct(
        rt,
        url_class,
        &.{mod_text(rt, "https://e.com/a?b=1#c")},
        url_class,
    );
    const formatted = test_runtime.outcome_of(rt, function.call(
        rt,
        format,
        undefined_value,
        &.{made},
    ));
    try mod_expect_outcome_text(rt, formatted, "https://e.com/a?b=1#c");
    const formatted_text = test_runtime.outcome_of(rt, function.call(
        rt,
        format,
        undefined_value,
        &.{mod_text(rt, "https://e.com/a")},
    ));
    try mod_expect_outcome_text(rt, formatted_text, "https://e.com/a");
    const options = try test_runtime.call_value(rt, "JSON.parse", undefined_value, &.{
        mod_text(rt, "{\"protocol\":\"https:\",\"host\":\"e.com\",\"pathname\":\"/a\"," ++
            "\"search\":\"?b=1\"}"),
    });
    const formatted_options = test_runtime.outcome_of(rt, function.call(
        rt,
        format,
        undefined_value,
        &.{options},
    ));
    try mod_expect_outcome_text(rt, formatted_options, "https://e.com/a?b=1");
    const to_http = try mod_prop(rt, url_module, "urlToHttpOptions");
    const with_auth = try function.construct(
        rt,
        url_class,
        &.{mod_text(rt, "https://user:pass@e.com:8443/a?b=1")},
        url_class,
    );
    const http_options = try function.call(rt, to_http, undefined_value, &.{with_auth});
    try mod_expect_text(rt, try mod_prop(rt, http_options, "protocol"), "https:");
    try mod_expect_text(rt, try mod_prop(rt, http_options, "hostname"), "e.com");
    try mod_expect_text(rt, try mod_prop(rt, http_options, "pathname"), "/a");
    try mod_expect_text(rt, try mod_prop(rt, http_options, "search"), "?b=1");
    try mod_expect_text(rt, try mod_prop(rt, http_options, "path"), "/a?b=1");
    try mod_expect_text(rt, try mod_prop(rt, http_options, "auth"), "user:pass");
    try mod_expect_text(rt, try mod_prop(rt, http_options, "hash"), "");
    try testing.expectEqual(
        @as(f64, 8443),
        value_module.to_number_unchecked(try mod_prop(rt, http_options, "port")),
    );
    const plain_http = try function.construct(
        rt,
        url_class,
        &.{mod_text(rt, "http://e.com/a")},
        url_class,
    );
    const plain_options = try function.call(rt, to_http, undefined_value, &.{plain_http});
    try mod_expect_text(rt, try mod_prop(rt, plain_options, "path"), "/a");
    try testing.expectEqual(undefined_value, try mod_prop(rt, plain_options, "port"));
    try testing.expectEqual(undefined_value, try mod_prop(rt, plain_options, "auth"));
    const wrong_scheme = test_runtime.outcome_of(rt, function.call(
        rt,
        file_to_path,
        undefined_value,
        &.{mod_text(rt, "https://e.com/")},
    ));
    try mod_expect_thrown(rt, wrong_scheme, "TypeError", "ERR_INVALID_URL_SCHEME");
    const wrong_type = test_runtime.outcome_of(rt, function.call(
        rt,
        path_to_file,
        undefined_value,
        &.{test_runtime.number(5)},
    ));
    try mod_expect_thrown(rt, wrong_type, "TypeError", "ERR_INVALID_ARG_TYPE");
    const relative_file = try function.call(
        rt,
        path_to_file,
        undefined_value,
        &.{mod_text(rt, "rel/path.txt")},
    );
    const relative_href = try mod_prop(rt, relative_file, "href");
    try testing.expect(value_module.is_string(relative_href));
    try testing.expect(string.length_of(relative_href) > "file:///rel/path.txt".len);
}

test "URLPattern through node:url" {
    //
    // A pattern from an init object and from a string reads back its components,
    // test gives true and false, exec gives the groups and inputs or null, and a
    // pattern node cannot compile throws a TypeError.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const pattern_class = modules.export_of("node:url", "URLPattern");
    const init = try test_runtime.call_value(rt, "JSON.parse", undefined_value, &.{
        mod_text(rt, "{\"pathname\":\"/books/:id\"}"),
    });
    const pattern = try function.construct(rt, pattern_class, &.{init}, pattern_class);
    try mod_expect_text(rt, try mod_prop(rt, pattern, "pathname"), "/books/:id");
    try mod_expect_text(rt, try mod_prop(rt, pattern, "protocol"), "*");
    try mod_expect_text(rt, try mod_prop(rt, pattern, "hostname"), "*");
    const matched = mod_call(rt, pattern, "test", &.{mod_text(rt, "https://e.com/books/42")});
    try testing.expectEqual(value_module.true_value, matched.value);
    const unmatched = mod_call(rt, pattern, "test", &.{mod_text(rt, "https://e.com/authors/42")});
    try testing.expectEqual(value_module.false_value, unmatched.value);
    const exec = mod_call(rt, pattern, "exec", &.{mod_text(rt, "https://e.com/books/42")});
    try testing.expect(exec == .value);
    const pathname = try mod_prop(rt, exec.value, "pathname");
    const groups = try mod_prop(rt, pathname, "groups");
    try mod_expect_text(rt, try mod_prop(rt, groups, "id"), "42");
    try mod_expect_text(rt, try mod_prop(rt, pathname, "input"), "/books/42");
    const inputs = try mod_prop(rt, exec.value, "inputs");
    try testing.expectEqual(@as(u64, 1), try node_shared.array_length(rt, inputs));
    try mod_expect_text(rt, try node_shared.array_at(rt, inputs, 0), "https://e.com/books/42");
    const none = mod_call(rt, pattern, "exec", &.{mod_text(rt, "https://e.com/x")});
    try testing.expectEqual(value_module.null_value, none.value);
    const from_text = try function.construct(
        rt,
        pattern_class,
        &.{mod_text(rt, "https://*.example.com/:id(\\d+)")},
        pattern_class,
    );
    try mod_expect_text(rt, try mod_prop(rt, from_text, "protocol"), "https");
    try mod_expect_text(rt, try mod_prop(rt, from_text, "hostname"), "*.example.com");
    try mod_expect_text(rt, try mod_prop(rt, from_text, "pathname"), "/:id(\\d+)");
    const digits = mod_call(rt, from_text, "test", &.{mod_text(rt, "https://a.example.com/123")});
    try testing.expectEqual(value_module.true_value, digits.value);
    const letters = mod_call(rt, from_text, "test", &.{mod_text(rt, "https://a.example.com/abc")});
    try testing.expectEqual(value_module.false_value, letters.value);
    const full_init = try test_runtime.call_value(rt, "JSON.parse", undefined_value, &.{
        mod_text(rt, "{\"protocol\":\"https\",\"hostname\":\"e.com\",\"port\":\"8080\"," ++
            "\"pathname\":\"/a/*\",\"search\":\"x=:v\",\"hash\":\"frag\"}"),
    });
    const full = try function.construct(rt, pattern_class, &.{full_init}, pattern_class);
    const components = [_][2][]const u8{
        .{ "protocol", "https" },
        .{ "username", "*" },
        .{ "password", "*" },
        .{ "hostname", "e.com" },
        .{ "port", "8080" },
        .{ "pathname", "/a/*" },
        .{ "search", "x=:v" },
        .{ "hash", "frag" },
    };
    for (components) |component| {
        try mod_expect_text(rt, try mod_prop(rt, full, component[0]), component[1]);
    }
    try testing.expectEqual(
        value_module.false_value,
        try mod_prop(rt, full, "hasRegExpGroups"),
    );
    const full_match = mod_call(
        rt,
        full,
        "test",
        &.{mod_text(rt, "https://e.com:8080/a/b/c?x=1#frag")},
    );
    try testing.expectEqual(value_module.true_value, full_match.value);
    const bad_init = try test_runtime.call_value(rt, "JSON.parse", undefined_value, &.{
        mod_text(rt, "{\"pathname\":\"/:id(\"}"),
    });
    try mod_expect_thrown(rt, mod_construct(rt, pattern_class, &.{bad_init}), "TypeError", null);
    const empty = try function.construct(rt, pattern_class, &.{}, pattern_class);
    const any = mod_call(rt, empty, "test", &.{mod_text(rt, "https://e.com/anything")});
    try testing.expectEqual(value_module.true_value, any.value);
}

// The options object { windows } the path functions of node:url take.
fn path_options(rt: *Runtime, windows: bool) !Value {
    const options = object.create_plain_object(rt);
    const held = if (windows) value_module.true_value else value_module.false_value;
    try object.set_property(rt, options, define.key_of(rt, "windows"), held);
    return options;
}

test "pathToFileURL escapes a path and reads a Windows network path as node does" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: node_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    const url_module = modules.export_of("node:url", "default");
    const path_to_file = try mod_prop(rt, url_module, "pathToFileURL");
    const cases = [_]struct { []const u8, bool, []const u8 }{
        .{ "/a#b?c%d", false, "file:///a%23b%3Fc%25d" },
        .{ "/a[b]^c|d~e\\f\tg\nh", false, "file:///a%5Bb%5D%5Ec%7Cd%7Ee%5Cf%09g%0Ah" },
        .{ "/a/../b//c/", false, "file:///b/c/" },
        .{ "/%2e%2e/a", false, "file:///%252e%252e/a" },
        .{ "C:\\x y\\", true, "file:///C:/x%20y/" },
        .{ "C:/x/", true, "file:///C:/x/" },
        .{ "\\\\server\\share\\a#b", true, "file://server/share/a%23b" },
        .{ "\\\\localhost\\c", true, "file:///c" },
        .{ "\\\\?\\UNC\\server\\a\\b", true, "file://server/a/b" },
        .{ "\\\\?\\C:\\a", true, "file:///C:/a" },
    };
    for (cases) |case| {
        const url = try function.call(rt, path_to_file, undefined_value, &.{ mod_text(rt, case[0]), try path_options(rt, case[1]) });
        try mod_expect_text(rt, try mod_prop(rt, url, "href"), case[2]);
    }
    const failures = [_]struct { []const u8, []const u8 }{
        .{ "\\\\server", "ERR_INVALID_ARG_VALUE" },
        .{ "\\\\\\x", "ERR_INVALID_ARG_VALUE" },
        .{ "\\\\a b\\c", "ERR_INVALID_URL" },
        .{ "\\\\server:80\\c", "ERR_INVALID_URL" },
    };
    for (failures) |failure| {
        const outcome = test_runtime.outcome_of(rt, function.call(rt, path_to_file, undefined_value, &.{ mod_text(rt, failure[0]), try path_options(rt, true) }));
        try mod_expect_thrown(rt, outcome, "TypeError", failure[1]);
    }
}
