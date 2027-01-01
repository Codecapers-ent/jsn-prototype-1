//
// Tests inspect.zig.
//

const std = @import("std");
const define = @import("builtins/define.zig");
const function_module = @import("function.zig");
const inspect = @import("inspect.zig");
const object = @import("object.zig");
const proxy = @import("proxy.zig");
const runtime_state = @import("runtime-state.zig");
const string = @import("string.zig");
const symbol = @import("symbol.zig");
const symbol_builtins = @import("builtins/symbol.zig");
const test_runtime = @import("test-runtime.zig");
const typed_array_buffer = @import("typed-array-buffer.zig");
const value_module = @import("value.zig");

const testing = std.testing;
const Runtime = runtime_state.Runtime;
const Value = value_module.Value;
const number = test_runtime.number;
const text_of = test_runtime.text;
const undefined_value = value_module.undefined_value;

//
// Constructs the built-in at `path`; a throw fails the test.
//
fn make(rt: *Runtime, path: []const u8, arguments: []const Value) !Value {
    return switch (test_runtime.construct(rt, path, arguments)) {
        .value => |value| value,
        .thrown => error.TestUnexpectedResult,
    };
}

//
// Inspects a value and compares the text with the expected text.
//
fn expect_inspect(rt: *Runtime, value: Value, expected: []const u8) !void {
    var text: inspect.Text = .empty;
    defer text.deinit(runtime_state.system_allocator(rt));
    try inspect.inspect(rt, &text, value);
    try testing.expectEqualStrings(expected, text.items);
}

test "typed arrays inspect as sized lists" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    try expect_inspect(rt, try make(rt, "Int16Array", &.{number(0)}), "Int16Array(0) []");
    const bytes = try make(rt, "Uint8Array", &.{number(3)});
    _ = try object.set(rt, bytes, object.key_from_number(rt, 1), number(2), bytes);
    try expect_inspect(rt, bytes, "Uint8Array(3) [ 0, 2, 0 ]");
    const floats = try make(rt, "Float64Array", &.{number(1)});
    _ = try object.set(rt, floats, object.key_from_number(rt, 0), number(-0.0), floats);
    try expect_inspect(rt, floats, "Float64Array(1) [ -0 ]");
    try expect_inspect(rt, try make(rt, "BigInt64Array", &.{number(1)}), "BigInt64Array(1) [ 0n ]");
    try expect_inspect(rt, try make(rt, "Uint8Array", &.{number(7)}), "Uint8Array(7) [\n  0, 0, 0, 0,\n  0, 0, 0\n]");
    var text: inspect.Text = .empty;
    defer text.deinit(runtime_state.system_allocator(rt));
    try inspect.inspect(rt, &text, try make(rt, "Uint8Array", &.{number(101)}));
    try testing.expect(std.mem.endsWith(u8, text.items, "... 1 more item\n]"));
}

test "array buffers and data views inspect their contents" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const buffer = try make(rt, "ArrayBuffer", &.{number(2)});
    typed_array_buffer.bytes_of(typed_array_buffer.buffer_of(buffer))[0] = 0xab;
    try expect_inspect(rt, buffer, "ArrayBuffer { [Uint8Contents]: <ab 00>, [byteLength]: 2 }");
    try expect_inspect(rt, try make(rt, "SharedArrayBuffer", &.{number(1)}), "SharedArrayBuffer { [Uint8Contents]: <00>, [byteLength]: 1 }");
    try expect_inspect(rt, try make(rt, "DataView", &.{ buffer, number(1) }), "DataView {\n  [byteLength]: 1,\n  [byteOffset]: 1,\n  [buffer]: ArrayBuffer { [Uint8Contents]: <ab 00>, [byteLength]: 2 }\n}");
    var text: inspect.Text = .empty;
    defer text.deinit(runtime_state.system_allocator(rt));
    try inspect.inspect(rt, &text, try make(rt, "ArrayBuffer", &.{number(102)}));
    try testing.expect(std.mem.endsWith(u8, text.items, "00 ... 2 more bytes>,\n  [byteLength]: 102\n}"));
    text.clearRetainingCapacity();
    try inspect.inspect(rt, &text, try make(rt, "ArrayBuffer", &.{number(101)}));
    try testing.expect(std.mem.endsWith(u8, text.items, "00 ... 1 more byte>,\n  [byteLength]: 101\n}"));
    typed_array_buffer.detach(typed_array_buffer.buffer_of(buffer));
    try expect_inspect(rt, buffer, "ArrayBuffer { (detached), [byteLength]: 0 }");
}

//
// Calls the built-in at `path`; a throw fails the test.
//
fn call(rt: *Runtime, path: []const u8, this: Value, arguments: []const Value) !Value {
    return test_runtime.call_value(rt, path, this, arguments);
}

//
// Sets the property `key` of `target` to `value`.
//
fn put(rt: *Runtime, target: Value, key: []const u8, value: Value) !void {
    _ = try object.set(rt, target, object.key_from_bytes(rt, key), value, target);
}

//
// Returns an array of the values, made by Array.of.
//
fn array_of(rt: *Runtime, values: []const Value) !Value {
    return call(rt, "Array.of", undefined_value, values);
}

//
// Checks that the inspect text of a value ends with `suffix`.
//
fn expect_inspect_end(rt: *Runtime, value: Value, suffix: []const u8) !void {
    var text: inspect.Text = .empty;
    defer text.deinit(runtime_state.system_allocator(rt));
    try inspect.inspect(rt, &text, value);
    try testing.expect(std.mem.endsWith(u8, text.items, suffix));
}

test "arrays inspect with holes, groups, extra keys and a depth limit" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    try expect_inspect(rt, try array_of(rt, &.{ number(1), text_of(rt, "a"), value_module.true_value }), "[ 1, 'a', true ]");
    try expect_inspect(rt, try make(rt, "Array", &.{number(5)}), "[ <5 empty items> ]");
    const holes = try make(rt, "Array", &.{});
    _ = try object.set(rt, holes, object.key_from_number(rt, 2), number(1), holes);
    _ = try object.set(rt, holes, object.key_from_number(rt, 5), number(2), holes);
    try expect_inspect(rt, holes, "[ <2 empty items>, 1, <2 empty items>, 2 ]");
    var numbers: [30]Value = undefined;
    for (&numbers, 0..) |*item, index| {
        item.* = number(@floatFromInt(index * 7));
    }
    try expect_inspect(rt, try array_of(rt, &numbers),
        \\[
        \\    0,   7,  14,  21,  28,  35,  42,  49,
        \\   56,  63,  70,  77,  84,  91,  98, 105,
        \\  112, 119, 126, 133, 140, 147, 154, 161,
        \\  168, 175, 182, 189, 196, 203
        \\]
    );
    const words = [_][]const u8{ "alpha", "be", "c", "delta", "e", "foxtrot", "g", "hh", "iii", "j" };
    var strings: [words.len]Value = undefined;
    for (&strings, words) |*item, word| {
        item.* = text_of(rt, word);
    }
    try expect_inspect(rt, try array_of(rt, &strings),
        \\[
        \\  'alpha', 'be',
        \\  'c',     'delta',
        \\  'e',     'foxtrot',
        \\  'g',     'hh',
        \\  'iii',   'j'
        \\]
    );
    var ones: [120]Value = undefined;
    for (&ones) |*item| {
        item.* = number(1);
    }
    try expect_inspect_end(rt, try array_of(rt, &ones), "\n  1, 1, 1, 1,\n  ... 20 more items\n]");
    const innermost = try array_of(rt, &.{number(1)});
    const nested = try array_of(rt, &.{try array_of(rt, &.{try array_of(rt, &.{innermost})})});
    try expect_inspect(rt, nested, "[ [ [ [Array] ] ] ]");
    const with_key = try array_of(rt, &.{number(1)});
    try put(rt, with_key, "extra", number(2));
    try expect_inspect(rt, with_key, "[ 1, extra: 2 ]");
    try expect_inspect(rt, try call(rt, "Array.prototype.values", nested, &.{}), "Object [Array Iterator] {}");
}

test "objects inspect keys, cycles, symbols, getters and null prototypes" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const target = try make(rt, "Object", &.{});
    try put(rt, target, "a", number(1));
    try put(rt, target, "b-c", text_of(rt, "it's"));
    try put(rt, target, "q", text_of(rt, "say \"hi\" it's"));
    try put(rt, target, "r", text_of(rt, "a'b\"c`d"));
    try put(rt, target, "self", target);
    try expect_inspect(rt, target,
        \\<ref *1> {
        \\  a: 1,
        \\  'b-c': "it's",
        \\  q: `say "hi" it's`,
        \\  r: 'a\'b"c`d',
        \\  self: [Circular *1]
        \\}
    );
    const tag = symbol.create_symbol(rt, text_of(rt, "tag"));
    try expect_inspect(rt, tag, "Symbol(tag)");
    const keyed = try make(rt, "Object", &.{});
    _ = try object.set(rt, keyed, tag, number(2), keyed);
    try expect_inspect(rt, keyed, "{ Symbol(tag): 2 }");
    try expect_inspect(rt, try make(rt, "Proxy", &.{ keyed, try make(rt, "Object", &.{}) }), "Proxy({ Symbol(tag): 2 })");
    // A symbol key that is not enumerable shows only with showHidden, in brackets, as console.dir
    // does not show it at all; format_property is what writes the brackets.
    var hidden_entry: inspect.Text = .empty;
    defer hidden_entry.deinit(runtime_state.system_allocator(rt));
    const hidden = try make(rt, "Object", &.{});
    var hidden_descriptor: object.PropertyDescriptor = .{ .value = number(3), .fields = object.descriptor_field.has_value };
    _ = try object.define_own_property(rt, hidden, tag, &hidden_descriptor);
    var context: inspect.Context = .{};
    inspect.root_context(rt, &context);
    defer inspect.deinit_context(rt, &context);
    try inspect.format_property(rt, &context, &hidden_entry, hidden, tag, 0, .object_entries);
    try std.testing.expectEqualStrings("[Symbol(tag)]: 3", hidden_entry.items);
    try expect_inspect(rt, try call(rt, "Object.create", undefined_value, &.{value_module.null_value}), "[Object: null prototype] {}");
    const primitives = try make(rt, "Object", &.{});
    try put(rt, primitives, "n", value_module.null_value);
    try put(rt, primitives, "u", undefined_value);
    try put(rt, primitives, "neg", number(-0.0));
    try put(rt, primitives, "big", try call(rt, "BigInt", undefined_value, &.{number(5)}));
    try expect_inspect(rt, primitives, "{ n: null, u: undefined, neg: -0, big: 5n }");
    const with_getter = try make(rt, "Object", &.{});
    const descriptor = try make(rt, "Object", &.{});
    try put(rt, descriptor, "get", test_runtime.lookup(rt, "Math.random"));
    try put(rt, descriptor, "enumerable", value_module.true_value);
    _ = try call(rt, "Object.defineProperty", undefined_value, &.{ with_getter, text_of(rt, "g"), descriptor });
    try expect_inspect(rt, with_getter, "{ g: [Getter] }");
    const deep = try make(rt, "Object", &.{});
    const level_1 = try make(rt, "Object", &.{});
    const level_2 = try make(rt, "Object", &.{});
    const level_3 = try make(rt, "Object", &.{});
    try put(rt, level_3, "d", number(1));
    try put(rt, level_2, "c", level_3);
    try put(rt, level_1, "b", level_2);
    try put(rt, deep, "a", level_1);
    try expect_inspect(rt, deep, "{ a: { b: { c: [Object] } } }");
    try expect_inspect(rt, test_runtime.lookup(rt, "Math"), "Object [Math] {}");
    try expect_inspect(rt, test_runtime.lookup(rt, "JSON"), "Object [JSON] {}");
    const long_text = try make(rt, "Object", &.{});
    try put(rt, long_text, "text", text_of(rt, "line one is here\nline two is here and is longer than the rest of it, much longer than eighty\nthree"));
    try expect_inspect(rt, long_text,
        \\{
        \\  text: 'line one is here\n' +
        \\    'line two is here and is longer than the rest of it, much longer than eighty\n' +
        \\    'three'
        \\}
    );
}

test "collections, their iterators and weak references inspect their entries" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const keyed = try make(rt, "Object", &.{});
    _ = try object.set(rt, keyed, symbol.create_symbol(rt, text_of(rt, "tag")), number(2), keyed);
    const map = try make(rt, "Map", &.{});
    _ = try call(rt, "Map.prototype.set", map, &.{ text_of(rt, "k"), number(1) });
    _ = try call(rt, "Map.prototype.set", map, &.{ keyed, map });
    try expect_inspect(rt, map, "<ref *1> Map(2) { 'k' => 1, { Symbol(tag): 2 } => [Circular *1] }");
    try expect_inspect(rt, try call(rt, "Map.prototype.keys", map, &.{}), "[Map Iterator] { 'k', { Symbol(tag): 2 } }");
    try expect_inspect(rt, try make(rt, "Map", &.{}), "Map(0) {}");
    const small = try make(rt, "Map", &.{});
    _ = try call(rt, "Map.prototype.set", small, &.{ text_of(rt, "k"), number(1) });
    try expect_inspect(rt, try call(rt, "Map.prototype.entries", small, &.{}), "[Map Entries] { [ 'k', 1 ] }");
    const set = try make(rt, "Set", &.{});
    _ = try call(rt, "Set.prototype.add", set, &.{number(1)});
    _ = try call(rt, "Set.prototype.add", set, &.{text_of(rt, "x")});
    try expect_inspect(rt, set, "Set(2) { 1, 'x' }");
    try expect_inspect(rt, try make(rt, "Set", &.{}), "Set(0) {}");
    try expect_inspect(rt, try call(rt, "Set.prototype.values", set, &.{}), "[Set Iterator] { 1, 'x' }");
    const one = try make(rt, "Set", &.{});
    _ = try call(rt, "Set.prototype.add", one, &.{number(1)});
    try expect_inspect(rt, try call(rt, "Set.prototype.entries", one, &.{}), "[Set Entries] { [ 1, 1 ] }");
    try expect_inspect(rt, try make(rt, "WeakMap", &.{}), "WeakMap { <items unknown> }");
    try expect_inspect(rt, try make(rt, "WeakSet", &.{}), "WeakSet { <items unknown> }");
    try expect_inspect(rt, try make(rt, "WeakRef", &.{keyed}), "WeakRef {}");
}

test "functions, wrappers, dates, regular expressions, promises and errors inspect their base" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    try expect_inspect(rt, test_runtime.lookup(rt, "Math.max"), "[Function: max]");
    try expect_inspect(rt, test_runtime.lookup(rt, "Array"), "[Function: Array]");
    const sign = test_runtime.lookup(rt, "Math.sign");
    _ = try call(rt, "Object.setPrototypeOf", undefined_value, &.{ sign, value_module.null_value });
    try expect_inspect(rt, sign, "[Function (null prototype): sign]");
    try expect_inspect(rt, try make(rt, "Number", &.{number(-0.0)}), "[Number: -0]");
    try expect_inspect(rt, try make(rt, "String", &.{text_of(rt, "hey")}), "[String: 'hey']");
    try expect_inspect(rt, try make(rt, "Boolean", &.{value_module.false_value}), "[Boolean: false]");
    try expect_inspect(rt, try call(rt, "Object", undefined_value, &.{symbol.create_symbol(rt, text_of(rt, "tag"))}), "[Symbol: Symbol(tag)]");
    try expect_inspect(rt, try call(rt, "Object", undefined_value, &.{try call(rt, "BigInt", undefined_value, &.{number(12)})}), "[BigInt: 12n]");
    const orphan = try make(rt, "Number", &.{number(3)});
    _ = try call(rt, "Object.setPrototypeOf", undefined_value, &.{ orphan, value_module.null_value });
    try expect_inspect(rt, orphan, "[Number (null prototype): 3]");
    try expect_inspect(rt, try make(rt, "Date", &.{number(0)}), "1970-01-01T00:00:00.000Z");
    try expect_inspect(rt, try make(rt, "Date", &.{number(std.math.nan(f64))}), "Invalid Date");
    try expect_inspect(rt, try make(rt, "RegExp", &.{ text_of(rt, "a+"), text_of(rt, "gi") }), "/a+/gi");
    const promise_constructor = test_runtime.lookup(rt, "Promise");
    try expect_inspect(rt, try call(rt, "Promise.resolve", promise_constructor, &.{number(4)}), "Promise { 4 }");
    try expect_inspect(rt, try call(rt, "Promise.reject", promise_constructor, &.{number(4)}), "Promise { <rejected> 4 }");
    try expect_inspect(rt, try make(rt, "TypeError", &.{text_of(rt, "bad")}), "TypeError: bad\n    at <anonymous>");
    const no_stack = try make(rt, "RangeError", &.{text_of(rt, "m")});
    const stack_descriptor = try make(rt, "Object", &.{});
    try put(rt, stack_descriptor, "value", undefined_value);
    _ = try call(rt, "Object.defineProperty", undefined_value, &.{ no_stack, text_of(rt, "stack"), stack_descriptor });
    try expect_inspect(rt, no_stack, "[RangeError: m]");
}

test "strings inspect with escapes, surrogates and a length limit" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    try expect_inspect(rt, text_of(rt, "a\x01b\x7fc\x85d"), "'a\\x01b\\x7Fc\\x85d'");
    try expect_inspect(rt, string.string_from_utf16(rt, &.{ 'x', 0xD800, 'y' }), "'x\\ud800y'");
    try expect_inspect(rt, string.string_from_utf16(rt, &.{ 0xD83D, 0xDE00 }), "'\u{1F600}'");
    try expect_inspect(rt, text_of(rt, "'\"${x}"), "'\\'\"${x}'");
    try expect_inspect(rt, text_of(rt, "'\"`"), "'\\'\"`'");
    try expect_inspect(rt, text_of(rt, "line one is here\nline two is here and is longer than the rest of it\nthree"), "'line one is here\\nline two is here and is longer than the rest of it\\nthree'");
    const gpa = runtime_state.system_allocator(rt);
    const long = try gpa.alloc(u8, 10002);
    defer gpa.free(long);
    @memset(long, 'a');
    try expect_inspect_end(rt, text_of(rt, long), "aaa'... 2 more characters");
    try expect_inspect_end(rt, text_of(rt, long[0..10001]), "aaa'... 1 more character");
}

test "errors inspect their cause, errors, error and suppressed after their other keys" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const suppressed = try make(rt, "SuppressedError", &.{ number(1), number(2), text_of(rt, "m") });
    try put(rt, suppressed, "stack", text_of(rt, "S"));
    try expect_inspect(rt, suppressed, "[S] { [error]: 1, [suppressed]: 2 }");
    const list = try call(rt, "Array.of", undefined_value, &.{number(3)});
    const aggregate = try make(rt, "AggregateError", &.{ list, text_of(rt, "a") });
    try put(rt, aggregate, "stack", text_of(rt, "A"));
    try put(rt, aggregate, "extra", number(4));
    try expect_inspect(rt, aggregate, "[A] { extra: 4, [errors]: [ 3 ] }");
    _ = try call(rt, "Object.defineProperty", undefined_value, &.{ aggregate, text_of(rt, "errors"), try descriptor_of(rt, number(5)) });
    try expect_inspect(rt, aggregate, "[A] { extra: 4 }");
}

//
// A data descriptor object { value }, non-enumerable as defineProperty leaves it.
//
fn descriptor_of(rt: *Runtime, value: Value) !Value {
    const made = try make(rt, "Object", &.{});
    try put(rt, made, "value", value);
    return made;
}

test "a tag that ends with a dot and the constructor's name replaces the constructor" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    try expect_inspect(rt, try make(rt, "Intl.Collator", &.{}), "Intl.Collator {}");
    try expect_inspect(rt, try make(rt, "Intl.ListFormat", &.{}), "Intl.ListFormat {}");
    const map = try make(rt, "Map", &.{});
    const tag = runtime_state.well_known_symbol(rt, .to_string_tag);
    object.define_builtin_property(rt, map, tag, text_of(rt, "X.Map"));
    try expect_inspect(rt, map, "X.Map(0) {}");
}

//
// What the custom inspect method of the tests below saw: its depth argument, the options' depth
// and its third argument.
//
var seen_depth: Value = undefined_value;
var seen_options_depth: Value = undefined_value;
var seen_inspect: Value = undefined_value;

//
// A custom inspect method that records its arguments and returns "custom".
//
fn custom_text(rt: *Runtime, native_call: *const define.NativeCall) runtime_state.Thrown!Value {
    seen_depth = define.argument(native_call, 0);
    seen_options_depth = try object.get_property(rt, define.argument(native_call, 1), define.key_of(rt, "depth"));
    seen_inspect = define.argument(native_call, 2);
    return string.string_from_latin1(rt, "custom");
}

//
// A custom inspect method that returns two lines.
//
fn custom_lines(rt: *Runtime, native_call: *const define.NativeCall) runtime_state.Thrown!Value {
    _ = native_call;
    return string.string_from_latin1(rt, "one\ntwo");
}

//
// A custom inspect method that returns the object it was called on.
//
fn custom_self(rt: *Runtime, native_call: *const define.NativeCall) runtime_state.Thrown!Value {
    _ = rt;
    return native_call.this;
}

//
// A custom inspect method that returns a number in the object's place.
//
fn custom_number(rt: *Runtime, native_call: *const define.NativeCall) runtime_state.Thrown!Value {
    _ = rt;
    _ = native_call;
    return number(42);
}

//
// Makes an object whose util.inspect.custom method is the native `body`.
//
fn with_custom(rt: *Runtime, comptime body: define.NativeBody) !Value {
    const made = object.create_object(rt, runtime_state.intrinsic(rt, .object_prototype));
    const key = symbol_builtins.registered_symbol(rt, string.string_from_latin1(rt, "nodejs.util.inspect.custom"));
    try object.set_property(rt, made, key, define.create_function(rt, body, define.key_of(rt, "custom"), 0));
    return made;
}

test "a custom inspect method formats its object, also nested, with the depth left" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const custom = try with_custom(rt, custom_text);
    try expect_inspect(rt, custom, "custom");
    try testing.expectEqual(number(2), seen_depth);
    try testing.expectEqual(number(2), seen_options_depth);
    try testing.expect(object.is_callable(seen_inspect));
    const outer = object.create_object(rt, runtime_state.intrinsic(rt, .object_prototype));
    try object.set_property(rt, outer, define.key_of(rt, "a"), custom);
    try expect_inspect(rt, outer, "{ a: custom }");
    try testing.expectEqual(number(1), seen_depth);

    const lines = try with_custom(rt, custom_lines);
    const holder = object.create_object(rt, runtime_state.intrinsic(rt, .object_prototype));
    try object.set_property(rt, holder, define.key_of(rt, "b"), lines);
    try object.set_property(rt, outer, define.key_of(rt, "a"), holder);
    try expect_inspect(rt, outer, "{\n  a: {\n    b: one\n    two\n  }\n}");

    try expect_inspect(rt, try with_custom(rt, custom_number), "42");
    try expect_inspect(rt, try with_custom(rt, custom_self), "{ Symbol(nodejs.util.inspect.custom): [Function: custom] }");
}

test "inspect_without_custom and the customInspect option leave the custom method alone" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const custom = try with_custom(rt, custom_number);
    const gpa = runtime_state.system_allocator(rt);
    var text: inspect.Text = .empty;
    defer text.deinit(gpa);
    try inspect.inspect_without_custom(rt, &text, custom, 0);
    try testing.expectEqualStrings("{ Symbol(nodejs.util.inspect.custom): [Function: custom] }", text.items);

    const options = object.create_object(rt, runtime_state.intrinsic(rt, .object_prototype));
    try object.set_property(rt, options, define.key_of(rt, "customInspect"), value_module.false_value);
    text.clearRetainingCapacity();
    try inspect.inspect_with_options(rt, &text, custom, options);
    try testing.expectEqualStrings("{ Symbol(nodejs.util.inspect.custom): [Function: custom] }", text.items);
}

test "inspect_with_options reads depth, null depth and the caller's other options" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const custom = try with_custom(rt, custom_text);
    const options = object.create_object(rt, runtime_state.intrinsic(rt, .object_prototype));
    try object.set_property(rt, options, define.key_of(rt, "depth"), value_module.null_value);
    const user = object.create_object(rt, runtime_state.intrinsic(rt, .object_prototype));
    try object.set_property(rt, user, define.key_of(rt, "extra"), number(7));
    try object.set_property(rt, options, define.key_of(rt, "userOptions"), user);
    const gpa = runtime_state.system_allocator(rt);
    var text: inspect.Text = .empty;
    defer text.deinit(gpa);
    try inspect.inspect_with_options(rt, &text, custom, options);
    try testing.expectEqualStrings("custom", text.items);
    try testing.expectEqual(value_module.null_value, seen_depth);

    var context: inspect.Context = .{ .options = options };
    inspect.root_context(rt, &context);
    defer inspect.deinit_context(rt, &context);
    const made = try inspect.custom_options(rt, &context, false);
    try testing.expectEqual(number(7), try object.get_property(rt, made, define.key_of(rt, "extra")));
    try testing.expect(object.is_callable(try object.get_property(rt, made, define.key_of(rt, "stylize"))));
    var defaults: inspect.Context = .{ .depth = std.math.maxInt(u64) };
    inspect.root_context(rt, &defaults);
    defer inspect.deinit_context(rt, &defaults);
    const default_options = try inspect.custom_options(rt, &defaults, false);
    try testing.expectEqual(number(std.math.inf(f64)), try object.get_property(rt, default_options, define.key_of(rt, "depth")));
    try testing.expectEqual(number(80), try object.get_property(rt, default_options, define.key_of(rt, "breakLength")));
}

test "a depth below zero shows even the value itself in its short form" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const value = object.create_object(rt, runtime_state.intrinsic(rt, .object_prototype));
    try object.set_property(rt, value, define.key_of(rt, "a"), number(1));
    const options = object.create_object(rt, runtime_state.intrinsic(rt, .object_prototype));
    try object.set_property(rt, options, define.key_of(rt, "depth"), number(-1));
    const gpa = runtime_state.system_allocator(rt);
    var text: inspect.Text = .empty;
    defer text.deinit(gpa);
    try inspect.inspect_with_options(rt, &text, value, options);
    try testing.expectEqualStrings("[Object]", text.items);

    try object.set_property(rt, options, define.key_of(rt, "depth"), number(0));
    text.clearRetainingCapacity();
    try inspect.inspect_with_options(rt, &text, value, options);
    try testing.expectEqualStrings("{ a: 1 }", text.items);
}

test "depth_limit_of turns a depth option into a limit" {
    try testing.expectEqual(inspect.default_depth, inspect.depth_limit_of(undefined_value));
    try testing.expectEqual(@as(u64, 0), inspect.depth_limit_of(number(-1)));
    try testing.expectEqual(@as(u64, 0), inspect.depth_limit_of(number(std.math.nan(f64))));
    try testing.expectEqual(@as(u64, 3), inspect.depth_limit_of(number(3.7)));
    try testing.expectEqual(std.math.maxInt(u64), inspect.depth_limit_of(number(std.math.inf(f64))));
}

test "the fallback inspect function and stylize_no_color" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const fallback = define.create_function(rt, inspect.inspect_function, define.key_of(rt, "inspect"), 2);
    const list = try make(rt, "Array", &.{ number(1), number(2) });
    try test_runtime.expect_text(rt, test_runtime.outcome_of(rt, function_module.call(rt, fallback, undefined_value, &.{list})), "[ 1, 2 ]");
    const stylize = define.create_function(rt, inspect.stylize_no_color, define.key_of(rt, "stylize"), 1);
    const word = string.string_from_latin1(rt, "word");
    try testing.expectEqual(word, try function_module.call(rt, stylize, undefined_value, &.{ word, word }));
}

test "proxies inspect as their target inside Proxy(...) and revoked ones as <Revoked Proxy>" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const target = try make(rt, "Array", &.{ number(1), number(2) });
    const handler = object.create_object(rt, runtime_state.intrinsic(rt, .object_prototype));
    const wrapped = try make(rt, "Proxy", &.{ target, handler });
    try expect_inspect(rt, wrapped, "Proxy([ 1, 2 ])");
    try expect_inspect(rt, try make(rt, "Proxy", &.{ wrapped, handler }), "Proxy(Proxy([ 1, 2 ]))");
    const revoked = try make(rt, "Proxy", &.{ object.create_object(rt, value_module.null_value), handler });
    proxy.revoke(revoked);
    try expect_inspect(rt, revoked, "<Revoked Proxy>");
    try expect_inspect(rt, try make(rt, "Proxy", &.{ revoked, handler }), "Proxy(<Revoked Proxy>)");
    const custom = try with_custom(rt, custom_number);
    try expect_inspect(rt, try make(rt, "Proxy", &.{ custom, handler }), "42");
}

test "__append_repeated_text appends a piece a number of times" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var text: inspect.Text = .empty;
    defer text.deinit(runtime_state.system_allocator(rt));
    inspect.__append_repeated_text(rt, &text, "ab", 3);
    inspect.__append_repeated_text(rt, &text, "c", 0);
    try testing.expectEqualStrings("ababab", text.items);
}

test "a custom inspect method of an object from another context gets only primitive options" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const options = object.create_object(rt, runtime_state.intrinsic(rt, .object_prototype));
    const user = object.create_object(rt, runtime_state.intrinsic(rt, .object_prototype));
    try object.set_property(rt, user, define.key_of(rt, "kept"), number(1));
    try object.set_property(rt, user, define.key_of(rt, "dropped"), user);
    try object.set_property(rt, options, define.key_of(rt, "userOptions"), user);
    var context: inspect.Context = .{ .options = options };
    inspect.root_context(rt, &context);
    defer inspect.deinit_context(rt, &context);
    const made = try inspect.custom_options(rt, &context, true);
    try testing.expectEqual(value_module.null_value, try object.get_prototype_of(rt, made));
    try testing.expectEqual(number(1), try object.get_property(rt, made, define.key_of(rt, "kept")));
    try testing.expectEqual(undefined_value, try object.get_property(rt, made, define.key_of(rt, "dropped")));
    const keys = try object.own_property_keys(rt, made);
    const last = object.keys_of(keys)[keys.count - 1];
    try testing.expectEqual(define.key_of(rt, "stylize"), last);

    try testing.expect(inspect.__inherits_object_prototype(rt, options));
    try testing.expect(!inspect.__inherits_object_prototype(rt, object.create_object(rt, value_module.null_value)));
}

//
// An array of the given strings, for the identicalSequenceRange test.
//
fn string_array(rt: *Runtime, items: []const []const u8) !Value {
    const array = @import("array.zig");
    var values: [8]Value = undefined;
    for (items, 0..) |item, index| values[index] = text_of(rt, item);
    return array.create_array_from(rt, values[0..items.len]);
}

test "identicalSequenceRange finds more than three entries in a row that b also holds" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const node_shared = @import("builtins/node-shared.zig");
    const a = try string_array(rt, &.{ "x", "a", "b", "c", "d", "e" });
    const b = try string_array(rt, &.{ "y", "a", "b", "c", "d", "z" });
    const found = try inspect.identical_sequence_range(rt, a, b);
    try testing.expectEqual(number(4), try node_shared.array_at(rt, found, 0));
    try testing.expectEqual(number(1), try node_shared.array_at(rt, found, 1));
    // Three in a row are not enough, and neither are too few entries left in b.
    const short = try string_array(rt, &.{ "a", "b", "c", "q", "r" });
    const none = try inspect.identical_sequence_range(rt, a, short);
    try testing.expectEqual(number(0), try node_shared.array_at(rt, none, 0));
    try testing.expectEqual(number(0), try node_shared.array_at(rt, none, 1));
    const tail = try string_array(rt, &.{ "p", "q", "a", "b", "c" });
    try testing.expectEqual(number(0), try node_shared.array_at(rt, try inspect.identical_sequence_range(rt, a, tail), 0));
    const three = try string_array(rt, &.{ "a", "b", "c", "x", "y", "z", "w" });
    try testing.expectEqual(number(0), try node_shared.array_at(rt, try inspect.identical_sequence_range(rt, a, three), 0));
}

//
// The body of the class Box, which the test below never calls.
//
fn box_body(_: *Runtime, _: *const define.NativeCall) runtime_state.Thrown!Value {
    return undefined_value;
}

//
// Wraps a value in an object of one kind: what the test below nests.
//
fn wrap_in(rt: *Runtime, name: []const u8, class_prototype: Value, value: Value) !Value {
    const array = @import("array.zig");
    const node_shared = @import("builtins/node-shared.zig");
    if (std.mem.eql(u8, name, "Array")) {
        return array.create_array_from(rt, &.{value});
    }
    if (std.mem.eql(u8, name, "Map")) {
        const map = try make(rt, "Map", &.{});
        _ = try test_runtime.call_value(rt, "Map.prototype.set", map, &.{ number(1), value });
        return map;
    }
    if (std.mem.eql(u8, name, "Set")) {
        const set = try make(rt, "Set", &.{});
        _ = try test_runtime.call_value(rt, "Set.prototype.add", set, &.{value});
        return set;
    }
    const plain = std.mem.eql(u8, name, "Object");
    const made = if (plain) object.create_plain_object(rt) else object.create_object(rt, class_prototype);
    try node_shared.set_property(rt, made, "value", value);
    return made;
}

test "a value nested too deeply for the stack is interrupted where the stack runs out" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const array = @import("array.zig");
    // The prototype of a class named Box.
    const box = object.create_plain_object(rt);
    _ = define.create_constructor(rt, box_body, "Box", 1, box, runtime_state.intrinsic(rt, .function_prototype));
    for ([_][]const u8{ "Object", "Array", "Map", "Set", "Box" }) |name| {
        var value = number(1);
        for (0..20_000) |_| {
            value = try wrap_in(rt, name, box, value);
        }
        var written: inspect.Text = .empty;
        defer written.deinit(runtime_state.system_allocator(rt));
        // The entries beside the deep value are whole.
        const beside = array.create_array_from(rt, &.{ number(1), value, number(2) });
        try inspect.inspect_with_depth(rt, &written, beside, std.math.maxInt(u64));
        var expected: [128]u8 = undefined;
        const message = try std.fmt.bufPrint(&expected, "[{s}: Inspection interrupted prematurely. Maximum call stack size exceeded.]", .{name});
        try testing.expect(std.mem.indexOf(u8, written.items, message) != null);
        try testing.expect(std.mem.startsWith(u8, written.items, "[\n  1,\n  "));
        try testing.expect(std.mem.endsWith(u8, written.items, ",\n  2\n]"));
        try testing.expectEqual(value_module.undefined_value, rt.pending_exception);
    }
}

test "display_width counts terminal columns" {
    for ([_]struct { []const u8, u64 }{ .{ "", 0 }, .{ "abc", 3 }, .{ "a\u{2500}b", 3 }, .{ "\u{65e5}\u{672c}", 4 }, .{ "e\u{301}", 1 }, .{ "a\n\x7f\u{85}b", 2 }, .{ "\u{1f600}", 2 } }) |pair| {
        try testing.expectEqual(pair[1], inspect.display_width(pair[0]));
    }
}
