//
// Tests node-comparisons.zig: node's deep equality in its loose, strict and partial
// modes, over primitives, objects, arrays, sets, maps, views, dates, regular
// expressions, errors, boxed primitives, URLs and cycles, with the names, lengths
// and constructibility of the three exported functions and the helpers under them.
// Each test makes the module state from the primordials and util/types objects the
// dependencies give it, as evaluate_comparisons does.
//

const std = @import("std");
const attribute_module = @import("../property-table.zig");
const bigint = @import("../bigint.zig");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const function = @import("../function.zig");
const node_comparisons = @import("node-comparisons.zig");
const node_primordials = @import("node-primordials.zig");
const node_shared = @import("node-shared.zig");
const node_util_types = @import("node-util-types.zig");
const object = @import("../object.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const Runtime = runtime_state.Runtime;
const Value = value_module.Value;
const attribute = attribute_module.attribute;
const null_value = value_module.null_value;
const undefined_value = value_module.undefined_value;

//
// Makes the comparisons module state for a test runtime, from a fresh primordials
// object and the util/types checks object, as the module's dependencies give them.
//
fn make_state(rt: *Runtime) !Value {
    const primordials = try node_primordials.__make_primordials(rt);
    const types_state = try node_util_types.create_util_types(rt);
    const types = try node_shared.state_get(rt, types_state, "types");
    return node_comparisons.create_comparisons(rt, primordials, types);
}

//
// Calls the comparison function `name` in the state with two values and returns
// whether it gave true.
//
fn compare(rt: *Runtime, state: Value, name: []const u8, first: Value, second: Value) !bool {
    const made = try node_shared.state_get(rt, state, name);
    const result = try function.call(rt, made, undefined_value, &.{ first, second });
    return result == value_module.true_value;
}

//
// Returns whether the two values are strictly deep-equal.
//
fn strict(rt: *Runtime, state: Value, first: Value, second: Value) !bool {
    return compare(rt, state, "isDeepStrictEqual", first, second);
}

//
// Returns whether the two values are strictly deep-equal with skipPrototype set.
//
fn strict_skip(rt: *Runtime, state: Value, first: Value, second: Value) !bool {
    const made = try node_shared.state_get(rt, state, "isDeepStrictEqual");
    const arguments = [_]Value{ first, second, value_module.true_value };
    const result = try function.call(rt, made, undefined_value, &arguments);
    return result == value_module.true_value;
}

//
// Returns whether the two values are loosely deep-equal.
//
fn loose(rt: *Runtime, state: Value, first: Value, second: Value) !bool {
    return compare(rt, state, "isDeepEqual", first, second);
}

//
// Returns whether the first value partially and strictly deep-equals the second.
//
fn partial(rt: *Runtime, state: Value, first: Value, second: Value) !bool {
    return compare(rt, state, "isPartialStrictEqual", first, second);
}

//
// Returns a number value.
//
fn number(value: f64) Value {
    return value_module.from_number(value);
}

//
// Returns a string value for ASCII text.
//
fn text(rt: *Runtime, bytes: []const u8) Value {
    return node_shared.text_value(rt, bytes);
}

//
// Makes a plain object holding the named enumerable properties in order, from
// alternating names and values.
//
fn plain(rt: *Runtime, entries: []const Value) Value {
    const made = object.create_plain_object(rt);
    var index: usize = 0;
    while (index < entries.len) : (index += 2) {
        const name = string.units_of(rt, entries[index]).latin1.?;
        node_shared.define_data(rt, made, name, entries[index + 1], attribute.default_data);
    }
    return made;
}

//
// Makes an array holding `values` in order.
//
fn array_of(rt: *Runtime, values: []const Value) !Value {
    const made = node_shared.make_array(rt);
    for (values) |value| {
        _ = try node_shared.array_push(rt, made, value);
    }
    return made;
}

//
// Makes a set holding `values` in order.
//
fn set_of(rt: *Runtime, values: []const Value) !Value {
    const constructor = runtime_state.intrinsic(rt, .set_constructor);
    const made = try function.construct(rt, constructor, &.{}, constructor);
    for (values) |value| {
        _ = try node_shared.call_method(rt, made, "add", &.{value});
    }
    return made;
}

//
// Makes a map holding the entries of alternating keys and items in order.
//
fn map_of(rt: *Runtime, entries: []const Value) !Value {
    const constructor = runtime_state.intrinsic(rt, .map_constructor);
    const made = try function.construct(rt, constructor, &.{}, constructor);
    var index: usize = 0;
    while (index < entries.len) : (index += 2) {
        _ = try node_shared.call_method(rt, made, "set", &.{ entries[index], entries[index + 1] });
    }
    return made;
}

//
// Makes a value with the global constructor `name` and `arguments`.
//
fn construct_global(rt: *Runtime, name: []const u8, arguments: []const Value) !Value {
    const constructor = try node_shared.read_global(rt, name);
    return function.construct(rt, constructor, arguments, constructor);
}

//
// Makes a typed array of the global kind `name` holding the number elements given.
//
fn typed_array(rt: *Runtime, name: []const u8, elements: []const Value) !Value {
    const list = try array_of(rt, elements);
    return construct_global(rt, name, &.{list});
}

//
// Returns a new symbol with the description given.
//
fn symbol_of(rt: *Runtime, description: []const u8) !Value {
    const constructor = try node_shared.read_global(rt, "Symbol");
    return function.call(rt, constructor, undefined_value, &.{text(rt, description)});
}

//
// Defines enumerable property `key` of `target` with `value`, a symbol key included.
//
fn define_key(rt: *Runtime, target: Value, key: Value, value: Value) !void {
    const descriptor = object.data_descriptor(value, attribute.default_data);
    const property_key = try conversions.to_property_key(rt, key);
    try object.define_property_or_throw(rt, target, property_key, &descriptor);
}

//
// Returns property `name` of `target`, failing the test when reading it throws.
//
fn property(rt: *Runtime, target: Value, name: []const u8) !Value {
    return node_shared.property(rt, target, name);
}

//
// Returns the text of a Latin-1 string value, failing the test when it is not one.
//
fn text_of(rt: *Runtime, value: Value) ![]const u8 {
    try testing.expect(value_module.is_string(value));
    const units = string.units_of(rt, value);
    try testing.expect(units.latin1 != null);
    return units.latin1.?;
}

test "the mode numbers are node's" {
    //
    // Loose, partial, strict and strict without prototypes keep node's numbers, so
    // the comparisons the modes select are node's.
    //
    try testing.expectEqual(@as(u32, 0), @intFromEnum(node_comparisons.Mode.loose));
    try testing.expectEqual(@as(u32, 1), @intFromEnum(node_comparisons.Mode.partial));
    try testing.expectEqual(@as(u32, 2), @intFromEnum(node_comparisons.Mode.strict));
    const without = node_comparisons.Mode.strict_without_prototypes;
    try testing.expectEqual(@as(u32, 3), @intFromEnum(without));
    try testing.expectEqual(@as(u32, 2), node_comparisons.only_enumerable);
    try testing.expectEqual(@as(u32, 16), node_comparisons.skip_symbols);
}

test "the exported functions keep their names, lengths and prototypes" {
    //
    // The three functions are plain function declarations: named, of lengths 2, 3
    // and 2, each with a prototype, and constructible, with the object a new call
    // makes returned instead of the boolean. Cycle detection starts armed.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const names = [_][]const u8{ "isDeepEqual", "isDeepStrictEqual", "isPartialStrictEqual" };
    const lengths = [_]f64{ 2, 3, 2 };
    for (names, lengths) |name, length| {
        const made = try node_shared.state_get(rt, state, name);
        try testing.expectEqualStrings(name, try text_of(rt, try property(rt, made, "name")));
        const given = value_module.to_number_unchecked(try property(rt, made, "length"));
        try testing.expectEqual(length, given);
        try testing.expect(value_module.is_object(try property(rt, made, "prototype")));
        try testing.expect(object.is_constructor(made));
    }
    const deep_equal = try node_shared.state_get(rt, state, "isDeepEqual");
    const made = try function.construct(
        rt,
        deep_equal,
        &.{ number(1), number(1) },
        deep_equal,
    );
    try testing.expect(value_module.is_object(made));
    const detecting = try node_shared.state_get(rt, state, "detectCycles");
    try testing.expectEqual(value_module.true_value, detecting);
    const well_known = try node_shared.state_get(rt, state, "wellKnownConstructors");
    const array_constructor = try node_shared.read_global(rt, "Array");
    const known = try node_shared.call_method(rt, well_known, "has", &.{array_constructor});
    try testing.expectEqual(value_module.true_value, known);
}

test "primitives compare by the mode" {
    //
    // Identical primitives are equal in every mode, +0 and -0 differ outside loose
    // mode, NaN equals NaN, loose mode coerces, and distinct functions and symbols
    // are never equal.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    try testing.expect(try strict(rt, state, number(1), number(1)));
    try testing.expect(!try strict(rt, state, number(0), number(-0.0)));
    try testing.expect(try loose(rt, state, number(0), number(-0.0)));
    try testing.expect(!try partial(rt, state, number(0), number(-0.0)));
    const nan = number(std.math.nan(f64));
    try testing.expect(try strict(rt, state, nan, nan));
    try testing.expect(try loose(rt, state, nan, nan));
    try testing.expect(!try strict(rt, state, number(1), text(rt, "1")));
    try testing.expect(try loose(rt, state, number(1), text(rt, "1")));
    try testing.expect(try loose(rt, state, number(1), bigint.from_integer(rt, 1)));
    try testing.expect(!try strict(rt, state, number(1), bigint.from_integer(rt, 1)));
    try testing.expect(try loose(rt, state, null_value, undefined_value));
    try testing.expect(!try strict(rt, state, null_value, undefined_value));
    try testing.expect(try strict(rt, state, null_value, null_value));
    try testing.expect(!try loose(rt, state, number(1), null_value));
    const symbol = try symbol_of(rt, "x");
    try testing.expect(try strict(rt, state, symbol, symbol));
    try testing.expect(!try strict(rt, state, symbol, try symbol_of(rt, "x")));
    const first_function = try node_shared.state_get(rt, state, "isDeepEqual");
    const second_function = try node_shared.state_get(rt, state, "isDeepStrictEqual");
    try testing.expect(try strict(rt, state, first_function, first_function));
    try testing.expect(!try strict(rt, state, first_function, second_function));
    try testing.expect(!try loose(rt, state, first_function, second_function));
    try testing.expect(!try strict(rt, state, text(rt, "a"), text(rt, "b")));
    try testing.expect(try partial(rt, state, text(rt, "a"), text(rt, "a")));
}

test "plain objects compare by keys and values" {
    //
    // Key order does not matter, extra and missing keys differ, nested values
    // compare, non-enumerable properties are left out, and partial mode allows the
    // first object to hold more.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const first = plain(rt, &.{ text(rt, "a"), number(1), text(rt, "b"), number(2) });
    const second = plain(rt, &.{ text(rt, "b"), number(2), text(rt, "a"), number(1) });
    try testing.expect(try strict(rt, state, first, second));
    const third = plain(rt, &.{ text(rt, "a"), number(1) });
    try testing.expect(!try strict(rt, state, first, third));
    try testing.expect(try partial(rt, state, first, third));
    try testing.expect(!try partial(rt, state, third, first));
    const nested_first = plain(rt, &.{text(rt, "a"), plain(rt, &.{text(rt, "b"), number(1)})});
    const nested_second = plain(rt, &.{text(rt, "a"), plain(rt, &.{text(rt, "b"), number(2)})});
    try testing.expect(!try strict(rt, state, nested_first, nested_second));
    const hidden = plain(rt, &.{text(rt, "a"), number(1)});
    node_shared.define_data(rt, hidden, "secret", number(9), 0);
    try testing.expect(try strict(rt, state, hidden, third));
    try testing.expect(try loose(rt, state, first, second));
    const loose_first = plain(rt, &.{text(rt, "a"), number(1)});
    const loose_second = plain(rt, &.{text(rt, "a"), text(rt, "1")});
    try testing.expect(try loose(rt, state, loose_first, loose_second));
    try testing.expect(!try strict(rt, state, loose_first, loose_second));
}

test "symbol keys compare in the strict modes and partial mode" {
    //
    // The same symbol key matches in strict mode, a different symbol with the same
    // description does not, loose mode leaves symbol keys out of plain objects, and
    // partial mode checks the second object's symbols.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const symbol = try symbol_of(rt, "x");
    const first = plain(rt, &.{});
    try define_key(rt, first, symbol, number(1));
    const second = plain(rt, &.{});
    try define_key(rt, second, symbol, number(1));
    try testing.expect(try strict(rt, state, first, second));
    const third = plain(rt, &.{});
    try define_key(rt, third, try symbol_of(rt, "x"), number(1));
    try testing.expect(!try strict(rt, state, first, third));
    const empty = plain(rt, &.{});
    try testing.expect(try loose(rt, state, first, empty));
    try testing.expect(!try strict(rt, state, first, empty));
    try testing.expect(try partial(rt, state, first, empty));
    try testing.expect(!try partial(rt, state, empty, first));
}

test "strict mode checks constructors and prototypes" {
    //
    // A null-prototype object differs from a plain one in strict mode and matches
    // with skipPrototype, an own constructor property is compared, and a class
    // instance differs from a plain object with the same keys.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const null_prototype = object.create_object(rt, null_value);
    const empty = plain(rt, &.{});
    try testing.expect(!try strict(rt, state, null_prototype, empty));
    try testing.expect(try strict_skip(rt, state, null_prototype, empty));
    try testing.expect(try loose(rt, state, null_prototype, empty));
    const array_constructor = try node_shared.read_global(rt, "Array");
    const own_constructor = plain(rt, &.{text(rt, "constructor"), array_constructor});
    try testing.expect(!try strict(rt, state, own_constructor, empty));
    try testing.expect(!try strict(rt, state, empty, own_constructor));
    const instance = plain(rt, &.{text(rt, "x"), number(1)});
    const prototype = plain(rt, &.{});
    const class_function = try node_shared.state_get(rt, state, "isDeepEqual");
    node_shared.define_data(
        rt,
        prototype,
        "constructor",
        class_function,
        attribute.writable | attribute.configurable,
    );
    _ = try object.set_prototype_of(rt, instance, prototype);
    const plain_x = plain(rt, &.{text(rt, "x"), number(1)});
    try testing.expect(!try strict(rt, state, instance, plain_x));
    try testing.expect(try strict_skip(rt, state, instance, plain_x));
    const tagged = plain(rt, &.{});
    const tag = runtime_state.well_known_symbol(rt, .to_string_tag);
    try define_key(rt, tagged, tag, text(rt, "Foo"));
    try testing.expect(!try strict(rt, state, tagged, empty));
    const tagged_again = plain(rt, &.{});
    try define_key(rt, tagged_again, tag, text(rt, "Foo"));
    try testing.expect(try strict(rt, state, tagged, tagged_again));
}

test "arrays compare elements, holes and extra keys" {
    //
    // Elements compare in order, a hole differs from an owned undefined, loose mode
    // matches undefined with null and leaves symbol keys out, extra properties
    // count, and partial mode matches a subsequence, holes included.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const first = try array_of(rt, &.{ number(1), number(2), number(3) });
    const second = try array_of(rt, &.{ number(1), number(2), number(3) });
    try testing.expect(try strict(rt, state, first, second));
    const shorter = try array_of(rt, &.{ number(1), number(3) });
    try testing.expect(!try strict(rt, state, first, shorter));
    try testing.expect(try partial(rt, state, first, shorter));
    const reversed = try array_of(rt, &.{ number(3), number(1) });
    try testing.expect(!try partial(rt, state, first, reversed));
    const hole = node_shared.make_array(rt);
    try node_shared.set_property(rt, hole, "length", number(1));
    const owned_undefined = try array_of(rt, &.{undefined_value});
    try testing.expect(!try strict(rt, state, hole, owned_undefined));
    try testing.expect(!try loose(rt, state, hole, owned_undefined));
    const owned_null = try array_of(rt, &.{null_value});
    try testing.expect(try loose(rt, state, owned_undefined, owned_null));
    try testing.expect(!try strict(rt, state, owned_undefined, owned_null));
    const sparse = node_shared.make_array(rt);
    _ = try node_shared.array_push(rt, sparse, number(1));
    try node_shared.set_property(rt, sparse, "length", number(3));
    try node_shared.array_set(rt, sparse, 2, number(3));
    try testing.expect(try partial(rt, state, sparse, shorter));
    try testing.expect(try partial(rt, state, first, sparse));
    const extra = try array_of(rt, &.{number(1)});
    node_shared.define_data(rt, extra, "note", number(1), attribute.default_data);
    const plain_array = try array_of(rt, &.{number(1)});
    try testing.expect(!try strict(rt, state, extra, plain_array));
    const symbol = try symbol_of(rt, "x");
    const symbol_array = try array_of(rt, &.{number(1)});
    try define_key(rt, symbol_array, symbol, number(2));
    try testing.expect(try loose(rt, state, symbol_array, plain_array));
    try testing.expect(!try strict(rt, state, symbol_array, plain_array));
    try testing.expect(!try strict(rt, state, first, plain(rt, &.{})));
}

test "sets compare members in any order" {
    //
    // Members match by deep equality in any order, primitive members match loosely
    // in loose mode, null and undefined members are told apart outside loose mode,
    // small sets compare, and partial mode matches a subset.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const first = try set_of(rt, &.{ number(1), number(2), number(3) });
    const second = try set_of(rt, &.{ number(3), number(1), number(2) });
    try testing.expect(try strict(rt, state, first, second));
    const objects_first = try set_of(rt, &.{
        plain(rt, &.{text(rt, "a"), number(1)}),
        plain(rt, &.{text(rt, "b"), number(2)}),
        plain(rt, &.{text(rt, "c"), number(3)}),
    });
    const objects_second = try set_of(rt, &.{
        plain(rt, &.{text(rt, "c"), number(3)}),
        plain(rt, &.{text(rt, "a"), number(1)}),
        plain(rt, &.{text(rt, "b"), number(2)}),
    });
    try testing.expect(try strict(rt, state, objects_first, objects_second));
    const objects_third = try set_of(rt, &.{
        plain(rt, &.{text(rt, "c"), number(3)}),
        plain(rt, &.{text(rt, "a"), number(1)}),
        plain(rt, &.{text(rt, "b"), number(9)}),
    });
    try testing.expect(!try strict(rt, state, objects_first, objects_third));
    const small_first = try set_of(rt, &.{plain(rt, &.{text(rt, "a"), number(1)})});
    const small_second = try set_of(rt, &.{plain(rt, &.{text(rt, "a"), number(1)})});
    try testing.expect(try strict(rt, state, small_first, small_second));
    const pair_first = try set_of(rt, &.{
        plain(rt, &.{text(rt, "a"), number(1)}),
        plain(rt, &.{text(rt, "b"), number(2)}),
    });
    const pair_second = try set_of(rt, &.{
        plain(rt, &.{text(rt, "b"), number(2)}),
        plain(rt, &.{text(rt, "a"), number(1)}),
    });
    try testing.expect(try strict(rt, state, pair_first, pair_second));
    try testing.expect(try loose(
        rt,
        state,
        try set_of(rt, &.{number(1)}),
        try set_of(rt, &.{text(rt, "1")}),
    ));
    try testing.expect(try loose(
        rt,
        state,
        try set_of(rt, &.{null_value}),
        try set_of(rt, &.{undefined_value}),
    ));
    try testing.expect(!try strict(
        rt,
        state,
        try set_of(rt, &.{null_value}),
        try set_of(rt, &.{undefined_value}),
    ));
    try testing.expect(try partial(rt, state, first, try set_of(rt, &.{ number(3), number(1) })));
    try testing.expect(!try partial(rt, state, try set_of(rt, &.{number(1)}), first));
    try testing.expect(!try strict(rt, state, first, try map_of(rt, &.{})));
}

test "maps compare entries in any order" {
    //
    // Entries match by deep equality of keys and items in any order, primitive keys
    // match loosely in loose mode, a one-entry map compares directly, and partial
    // mode matches a subset of entries.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const first = try map_of(rt, &.{
        text(rt, "a"), number(1),
        text(rt, "b"), number(2),
    });
    const second = try map_of(rt, &.{
        text(rt, "b"), number(2),
        text(rt, "a"), number(1),
    });
    try testing.expect(try strict(rt, state, first, second));
    const objects_first = try map_of(rt, &.{
        plain(rt, &.{text(rt, "a"), number(1)}), number(1),
        plain(rt, &.{text(rt, "b"), number(2)}), number(2),
        plain(rt, &.{text(rt, "c"), number(3)}), number(3),
    });
    const objects_second = try map_of(rt, &.{
        plain(rt, &.{text(rt, "c"), number(3)}), number(3),
        plain(rt, &.{text(rt, "a"), number(1)}), number(1),
        plain(rt, &.{text(rt, "b"), number(2)}), number(2),
    });
    try testing.expect(try strict(rt, state, objects_first, objects_second));
    const single_first = try map_of(rt, &.{plain(rt, &.{text(rt, "a"), number(1)}), number(1)});
    const single_second = try map_of(rt, &.{plain(rt, &.{text(rt, "a"), number(1)}), number(1)});
    try testing.expect(try strict(rt, state, single_first, single_second));
    try testing.expect(try loose(
        rt,
        state,
        try map_of(rt, &.{ number(1), text(rt, "a") }),
        try map_of(rt, &.{ text(rt, "1"), text(rt, "a") }),
    ));
    try testing.expect(try loose(
        rt,
        state,
        try map_of(rt, &.{ null_value, text(rt, "a") }),
        try map_of(rt, &.{ undefined_value, text(rt, "a") }),
    ));
    try testing.expect(!try strict(
        rt,
        state,
        try map_of(rt, &.{ text(rt, "a"), number(1) }),
        try map_of(rt, &.{ text(rt, "a"), number(2) }),
    ));
    try testing.expect(try partial(
        rt,
        state,
        first,
        try map_of(rt, &.{ text(rt, "b"), number(2) }),
    ));
    try testing.expect(!try partial(
        rt,
        state,
        try map_of(rt, &.{ text(rt, "b"), number(2) }),
        first,
    ));
}

test "typed arrays, views and buffers compare by bytes" {
    //
    // The kind must match, bytes must match, float arrays compare element by
    // element in loose mode so NaN differs and signed zero matches, partial mode
    // matches a byte subsequence, and extra properties count.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const bytes_first = try typed_array(rt, "Uint8Array", &.{ number(1), number(2), number(3) });
    const bytes_second = try typed_array(rt, "Uint8Array", &.{ number(1), number(2), number(3) });
    try testing.expect(try strict(rt, state, bytes_first, bytes_second));
    const signed = try typed_array(rt, "Int8Array", &.{ number(1), number(2), number(3) });
    try testing.expect(!try strict(rt, state, bytes_first, signed));
    const bytes_third = try typed_array(rt, "Uint8Array", &.{ number(1), number(3) });
    try testing.expect(try partial(rt, state, bytes_first, bytes_third));
    try testing.expect(!try partial(rt, state, bytes_third, bytes_first));
    const nan_first = try typed_array(rt, "Float64Array", &.{number(std.math.nan(f64))});
    const nan_second = try typed_array(rt, "Float64Array", &.{number(std.math.nan(f64))});
    try testing.expect(try strict(rt, state, nan_first, nan_second));
    try testing.expect(!try loose(rt, state, nan_first, nan_second));
    const zero_first = try typed_array(rt, "Float64Array", &.{number(0)});
    const zero_second = try typed_array(rt, "Float64Array", &.{number(-0.0)});
    try testing.expect(try loose(rt, state, zero_first, zero_second));
    try testing.expect(!try strict(rt, state, zero_first, zero_second));
    const big_first = try typed_array(rt, "BigInt64Array", &.{bigint.from_integer(rt, 1)});
    const big_second = try typed_array(rt, "BigInt64Array", &.{bigint.from_integer(rt, 1)});
    try testing.expect(try strict(rt, state, big_first, big_second));
    const clamped = try typed_array(rt, "Uint8ClampedArray", &.{number(1)});
    const plain_bytes = try typed_array(rt, "Uint8Array", &.{number(1)});
    try testing.expect(!try strict(rt, state, clamped, plain_bytes));
    const buffer_first = try property(rt, bytes_first, "buffer");
    const buffer_second = try property(rt, bytes_second, "buffer");
    try testing.expect(try strict(rt, state, buffer_first, buffer_second));
    const small_buffer = try property(rt, bytes_third, "buffer");
    try testing.expect(!try strict(rt, state, buffer_first, small_buffer));
    const one_byte = try typed_array(rt, "Uint8Array", &.{number(2)});
    const one_buffer = try property(rt, one_byte, "buffer");
    try testing.expect(try partial(rt, state, buffer_first, one_buffer));
    const view_first = try construct_global(rt, "DataView", &.{buffer_first});
    const view_second = try construct_global(rt, "DataView", &.{buffer_second});
    try testing.expect(try strict(rt, state, view_first, view_second));
    try testing.expect(!try strict(rt, state, view_first, bytes_first));
    const extra = try typed_array(rt, "Uint8Array", &.{number(1)});
    node_shared.define_data(rt, extra, "note", number(1), attribute.default_data);
    try testing.expect(!try strict(rt, state, extra, plain_bytes));
    const shared = try construct_global(rt, "SharedArrayBuffer", &.{number(1)});
    const ordinary = try construct_global(rt, "ArrayBuffer", &.{number(1)});
    try testing.expect(!try strict(rt, state, shared, ordinary));
}

test "dates and regular expressions compare by value" {
    //
    // Dates match by time, invalid dates match each other, regular expressions
    // match by source, flags and lastIndex, and extra properties count for both.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const date_first = try construct_global(rt, "Date", &.{number(1000)});
    const date_second = try construct_global(rt, "Date", &.{number(1000)});
    try testing.expect(try strict(rt, state, date_first, date_second));
    const date_third = try construct_global(rt, "Date", &.{number(2000)});
    try testing.expect(!try strict(rt, state, date_first, date_third));
    const invalid_first = try construct_global(rt, "Date", &.{number(std.math.nan(f64))});
    const invalid_second = try construct_global(rt, "Date", &.{number(std.math.nan(f64))});
    try testing.expect(try strict(rt, state, invalid_first, invalid_second));
    try testing.expect(!try strict(rt, state, date_first, plain(rt, &.{})));
    const reg_first = try construct_global(rt, "RegExp", &.{ text(rt, "a+"), text(rt, "g") });
    const reg_second = try construct_global(rt, "RegExp", &.{ text(rt, "a+"), text(rt, "g") });
    try testing.expect(try strict(rt, state, reg_first, reg_second));
    try node_shared.set_property(rt, reg_first, "lastIndex", number(1));
    try testing.expect(!try strict(rt, state, reg_first, reg_second));
    const reg_third = try construct_global(rt, "RegExp", &.{ text(rt, "a+"), text(rt, "i") });
    try testing.expect(!try strict(rt, state, reg_second, reg_third));
    node_shared.define_data(rt, date_first, "note", number(1), attribute.default_data);
    try testing.expect(!try strict(rt, state, date_first, date_second));
}

test "errors compare by message, name, cause and errors" {
    //
    // Errors match by message and name, a cause must match and be owned by both
    // outside partial mode, aggregate errors compare their errors, and a plain
    // object with the same fields is not an error.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const first = try construct_global(rt, "Error", &.{text(rt, "boom")});
    const second = try construct_global(rt, "Error", &.{text(rt, "boom")});
    try testing.expect(try strict(rt, state, first, second));
    const third = try construct_global(rt, "Error", &.{text(rt, "bam")});
    try testing.expect(!try strict(rt, state, first, third));
    const type_error = try construct_global(rt, "TypeError", &.{text(rt, "boom")});
    try testing.expect(!try strict(rt, state, first, type_error));
    const options = plain(rt, &.{text(rt, "cause"), number(1)});
    const with_cause = try construct_global(rt, "Error", &.{ text(rt, "boom"), options });
    try testing.expect(!try strict(rt, state, with_cause, second));
    try testing.expect(try partial(rt, state, with_cause, second));
    try testing.expect(!try partial(rt, state, second, with_cause));
    const options_again = plain(rt, &.{text(rt, "cause"), number(1)});
    const with_cause_again = try construct_global(
        rt,
        "Error",
        &.{ text(rt, "boom"), options_again },
    );
    try testing.expect(try strict(rt, state, with_cause, with_cause_again));
    const aggregate_first = try construct_global(
        rt,
        "AggregateError",
        &.{ try array_of(rt, &.{number(1)}), text(rt, "many") },
    );
    const aggregate_second = try construct_global(
        rt,
        "AggregateError",
        &.{ try array_of(rt, &.{number(1)}), text(rt, "many") },
    );
    try testing.expect(try strict(rt, state, aggregate_first, aggregate_second));
    const aggregate_third = try construct_global(
        rt,
        "AggregateError",
        &.{ try array_of(rt, &.{number(2)}), text(rt, "many") },
    );
    try testing.expect(!try strict(rt, state, aggregate_first, aggregate_third));
    const fake = plain(rt, &.{
        text(rt, "name"),    text(rt, "Error"),
        text(rt, "message"), text(rt, "boom"),
    });
    try testing.expect(!try strict(rt, state, first, fake));
    try testing.expect(!try strict(rt, state, fake, first));
}

test "boxed primitives compare by wrapped value" {
    //
    // Each wrapper kind matches only its own kind with the same wrapped value, a
    // Number wrapper compares with Object.is, and a wrapper never matches the
    // primitive it wraps.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const number_first = try construct_global(rt, "Number", &.{number(std.math.nan(f64))});
    const number_second = try construct_global(rt, "Number", &.{number(std.math.nan(f64))});
    try testing.expect(try strict(rt, state, number_first, number_second));
    const zero_first = try construct_global(rt, "Number", &.{number(0)});
    const zero_second = try construct_global(rt, "Number", &.{number(-0.0)});
    try testing.expect(!try strict(rt, state, zero_first, zero_second));
    try testing.expect(!try strict(rt, state, zero_first, number(0)));
    const string_first = try construct_global(rt, "String", &.{text(rt, "a")});
    const string_second = try construct_global(rt, "String", &.{text(rt, "a")});
    try testing.expect(try strict(rt, state, string_first, string_second));
    try testing.expect(!try strict(rt, state, string_first, text(rt, "a")));
    const boolean_first = try construct_global(rt, "Boolean", &.{value_module.true_value});
    const boolean_second = try construct_global(rt, "Boolean", &.{value_module.true_value});
    try testing.expect(try strict(rt, state, boolean_first, boolean_second));
    const bigint_first = try construct_global(rt, "Object", &.{bigint.from_integer(rt, 3)});
    const bigint_second = try construct_global(rt, "Object", &.{bigint.from_integer(rt, 3)});
    try testing.expect(try strict(rt, state, bigint_first, bigint_second));
    const symbol = try symbol_of(rt, "x");
    const symbol_first = try construct_global(rt, "Object", &.{symbol});
    const symbol_second = try construct_global(rt, "Object", &.{symbol});
    try testing.expect(try strict(rt, state, symbol_first, symbol_second));
    const symbol_third = try construct_global(rt, "Object", &.{try symbol_of(rt, "x")});
    try testing.expect(!try strict(rt, state, symbol_first, symbol_third));
    try testing.expect(!try strict(rt, state, string_first, boolean_first));
}

test "urls, weak collections and promises" {
    //
    // A URL-shaped object matches by href with its keys compared too, and distinct
    // weak maps, weak sets and promises never match, while the same one does.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const tag = runtime_state.well_known_symbol(rt, .to_string_tag);
    const url_first = plain(rt, &.{
        text(rt, "href"),     text(rt, "https://example.com/"),
        text(rt, "protocol"), text(rt, "https:"),
        text(rt, "auth"),     undefined_value,
        text(rt, "path"),     undefined_value,
    });
    try define_key(rt, url_first, tag, text(rt, "URL"));
    const url_second = plain(rt, &.{
        text(rt, "href"),     text(rt, "https://example.com/"),
        text(rt, "protocol"), text(rt, "https:"),
        text(rt, "auth"),     undefined_value,
        text(rt, "path"),     undefined_value,
    });
    try define_key(rt, url_second, tag, text(rt, "URL"));
    try testing.expect(try strict(rt, state, url_first, url_second));
    const url_third = plain(rt, &.{
        text(rt, "href"),     text(rt, "https://other.example/"),
        text(rt, "protocol"), text(rt, "https:"),
        text(rt, "auth"),     undefined_value,
        text(rt, "path"),     undefined_value,
    });
    try define_key(rt, url_third, tag, text(rt, "URL"));
    try testing.expect(!try strict(rt, state, url_first, url_third));
    try testing.expect(try node_comparisons.is_url(rt, state, url_first));
    try testing.expect(!try node_comparisons.is_url(rt, state, null_value));
    try testing.expect(!try node_comparisons.is_url(rt, state, plain(rt, &.{})));
    const weak_first = try construct_global(rt, "WeakMap", &.{});
    const weak_second = try construct_global(rt, "WeakMap", &.{});
    try testing.expect(!try strict(rt, state, weak_first, weak_second));
    try testing.expect(try strict(rt, state, weak_first, weak_first));
    const weak_set_first = try construct_global(rt, "WeakSet", &.{});
    const weak_set_second = try construct_global(rt, "WeakSet", &.{});
    try testing.expect(!try strict(rt, state, weak_set_first, weak_set_second));
    const promise_constructor = try node_shared.read_global(rt, "Promise");
    const resolve = try property(rt, promise_constructor, "resolve");
    const promise_first = try function.call(rt, resolve, promise_constructor, &.{number(1)});
    const promise_second = try function.call(rt, resolve, promise_constructor, &.{number(1)});
    try testing.expect(!try strict(rt, state, promise_first, promise_second));
    try testing.expect(try strict(rt, state, promise_first, promise_first));
}

test "cycles compare through the memos" {
    //
    // Self-referring objects, arrays, sets, maps and error causes match their
    // counterparts, a cycle of a different structure does not, and the first cyclic
    // comparison arms cycle handling for the calls after it.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const first = plain(rt, &.{text(rt, "name"), text(rt, "a")});
    try node_shared.set_property(rt, first, "self", first);
    const second = plain(rt, &.{text(rt, "name"), text(rt, "a")});
    try node_shared.set_property(rt, second, "self", second);
    try testing.expect(try strict(rt, state, first, second));
    const detecting = try node_shared.state_get(rt, state, "detectCycles");
    try testing.expectEqual(value_module.false_value, detecting);
    const third = plain(rt, &.{text(rt, "name"), text(rt, "a")});
    try node_shared.set_property(rt, third, "self", plain(rt, &.{}));
    try testing.expect(!try strict(rt, state, first, third));
    const array_first = try array_of(rt, &.{number(1)});
    _ = try node_shared.array_push(rt, array_first, array_first);
    const array_second = try array_of(rt, &.{number(1)});
    _ = try node_shared.array_push(rt, array_second, array_second);
    try testing.expect(try strict(rt, state, array_first, array_second));
    const set_first = try set_of(rt, &.{});
    _ = try node_shared.call_method(rt, set_first, "add", &.{set_first});
    const set_second = try set_of(rt, &.{});
    _ = try node_shared.call_method(rt, set_second, "add", &.{set_second});
    try testing.expect(try strict(rt, state, set_first, set_second));
    const map_first = try map_of(rt, &.{});
    _ = try node_shared.call_method(rt, map_first, "set", &.{ map_first, map_first });
    const map_second = try map_of(rt, &.{});
    _ = try node_shared.call_method(rt, map_second, "set", &.{ map_second, map_second });
    try testing.expect(try strict(rt, state, map_first, map_second));
    const error_first = try construct_global(rt, "Error", &.{text(rt, "boom")});
    try node_shared.set_property(rt, error_first, "cause", error_first);
    const error_second = try construct_global(rt, "Error", &.{text(rt, "boom")});
    try node_shared.set_property(rt, error_second, "cause", error_second);
    try testing.expect(try strict(rt, state, error_first, error_second));
    const shared_first = plain(rt, &.{text(rt, "x"), number(1)});
    const holder_first = plain(rt, &.{
        text(rt, "left"),  shared_first,
        text(rt, "right"), shared_first,
    });
    const holder_second = plain(rt, &.{
        text(rt, "left"),  plain(rt, &.{text(rt, "x"), number(1)}),
        text(rt, "right"), plain(rt, &.{text(rt, "x"), number(1)}),
    });
    try testing.expect(try strict(rt, state, holder_first, holder_second));
}

//
// The getter body the getter tests define: counts its calls in the state it holds,
// throws the text "boom" on the first call when the state sets it to, and returns
// the value the state holds otherwise.
//
fn counting_getter_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const held = node_shared.state_of(call);
    const count = try node_shared.state_get(rt, held, "count");
    const next = value_module.to_number_unchecked(count) + 1;
    node_shared.state_set(rt, held, "count", number(next));
    const throws_first = try node_shared.state_get(rt, held, "throwsFirst");
    const throws_always = try node_shared.state_get(rt, held, "throwsAlways");
    if (throws_always == value_module.true_value) {
        return runtime_state.throw_value(rt, node_shared.text_value(rt, "boom"));
    }
    if (throws_first == value_module.true_value and next == 1) {
        return runtime_state.throw_value(rt, node_shared.text_value(rt, "boom"));
    }
    return node_shared.state_get(rt, held, "value");
}

test "a throwing getter retries once and arms cycle handling" {
    //
    // The first comparison that throws is retried with cycle memos, so a getter
    // that throws once and then returns a value still matches, its calls are counted, and
    // later comparisons run once through.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const held = node_shared.make_state(rt);
    node_shared.state_set(rt, held, "count", number(0));
    node_shared.state_set(rt, held, "throwsFirst", value_module.true_value);
    node_shared.state_set(rt, held, "throwsAlways", value_module.false_value);
    node_shared.state_set(rt, held, "value", number(1));
    const first = plain(rt, &.{});
    node_shared.define_accessor_on(rt, first, "x", counting_getter_body, null, held, true);
    const second = plain(rt, &.{text(rt, "x"), number(1)});
    try testing.expect(try strict(rt, state, first, second));
    const count = try node_shared.state_get(rt, held, "count");
    try testing.expectEqual(@as(f64, 2), value_module.to_number_unchecked(count));
    try testing.expect(try strict(rt, state, first, second));
    const again = try node_shared.state_get(rt, held, "count");
    try testing.expectEqual(@as(f64, 3), value_module.to_number_unchecked(again));
}

test "a getter that keeps throwing throws its value" {
    //
    // When the retry throws too, the thrown value reaches the caller unchanged.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const held = node_shared.make_state(rt);
    node_shared.state_set(rt, held, "count", number(0));
    node_shared.state_set(rt, held, "throwsFirst", value_module.false_value);
    node_shared.state_set(rt, held, "throwsAlways", value_module.true_value);
    node_shared.state_set(rt, held, "value", number(1));
    const first = plain(rt, &.{});
    node_shared.define_accessor_on(rt, first, "x", counting_getter_body, null, held, true);
    const second = plain(rt, &.{text(rt, "x"), number(1)});
    const made = try node_shared.state_get(rt, state, "isDeepStrictEqual");
    const outcome = test_runtime.outcome_of(
        rt,
        function.call(rt, made, undefined_value, &.{ first, second }),
    );
    switch (outcome) {
        .value => return error.TestExpectedThrow,
        .thrown => |thrown| {
            try testing.expectEqualStrings("boom", try text_of(rt, thrown));
        },
    }
    const count = try node_shared.state_get(rt, held, "count");
    try testing.expectEqual(@as(f64, 2), value_module.to_number_unchecked(count));
}

test "a proxy compares through its target" {
    //
    // A proxy of a plain object matches a plain object with the same keys, through
    // the property reads the comparison makes.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const target = plain(rt, &.{text(rt, "x"), number(1)});
    const proxy = try construct_global(rt, "Proxy", &.{ target, plain(rt, &.{}) });
    const second = plain(rt, &.{text(rt, "x"), number(1)});
    try testing.expect(try strict(rt, state, proxy, second));
}

test "the helpers under the comparisons" {
    //
    // The byte compare, the partial and similar checks, the tag checks, the loose
    // primitive search, the non-index keys, the entry destructuring and the module
    // assert each give node's answer directly.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    const bytes_first = try typed_array(rt, "Uint8Array", &.{ number(1), number(2) });
    const bytes_second = try typed_array(rt, "Uint8Array", &.{ number(1), number(3) });
    const compared = try node_comparisons.compare_bytes(rt, state, bytes_first, bytes_second);
    try testing.expectEqual(@as(f64, -1), value_module.to_number_unchecked(compared));
    const compared_back = try node_comparisons.compare_bytes(rt, state, bytes_second, bytes_first);
    try testing.expectEqual(@as(f64, 1), value_module.to_number_unchecked(compared_back));
    const compared_same = try node_comparisons.compare_bytes(rt, state, bytes_first, bytes_first);
    try testing.expectEqual(@as(f64, 0), value_module.to_number_unchecked(compared_same));
    try testing.expect(try node_comparisons.is_partial_uint8_array(
        rt,
        state,
        bytes_first,
        try typed_array(rt, "Uint8Array", &.{number(2)}),
    ));
    try testing.expect(try node_comparisons.are_similar_typed_arrays(
        rt,
        state,
        bytes_first,
        bytes_first,
    ));
    const buffer = try property(rt, bytes_first, "buffer");
    try testing.expect(try node_comparisons.are_equal_array_buffers(rt, state, buffer, buffer));
    try testing.expect(try node_comparisons.is_float_array(
        rt,
        state,
        try typed_array(rt, "Float32Array", &.{number(1)}),
    ));
    try testing.expect(!try node_comparisons.is_float_array(rt, state, bytes_first));
    try testing.expect(!try node_comparisons.has_unequal_tag(rt, state, bytes_first, bytes_second));
    const tagged = plain(rt, &.{});
    const tag = runtime_state.well_known_symbol(rt, .to_string_tag);
    try define_key(rt, tagged, tag, text(rt, "Foo"));
    try testing.expect(try node_comparisons.has_unequal_tag(rt, state, tagged, plain(rt, &.{})));
    try testing.expect(try node_comparisons.slow_has_unequal_tag(
        rt,
        state,
        text(rt, "[object Object]"),
        plain(rt, &.{}),
        tagged,
    ));
    try testing.expectEqual(
        null_value,
        node_comparisons.find_loose_matching_primitives(rt, undefined_value),
    );
    try testing.expectEqual(
        undefined_value,
        node_comparisons.find_loose_matching_primitives(rt, null_value),
    );
    const symbol = try symbol_of(rt, "x");
    try testing.expectEqual(
        value_module.false_value,
        node_comparisons.find_loose_matching_primitives(rt, symbol),
    );
    try testing.expectEqual(
        value_module.false_value,
        node_comparisons.find_loose_matching_primitives(rt, text(rt, "abc")),
    );
    try testing.expectEqual(
        value_module.true_value,
        node_comparisons.find_loose_matching_primitives(rt, text(rt, "12")),
    );
    try testing.expectEqual(
        value_module.true_value,
        node_comparisons.find_loose_matching_primitives(rt, value_module.true_value),
    );
    const mixed = try array_of(rt, &.{ number(1), number(2) });
    node_shared.define_data(rt, mixed, "note", number(1), attribute.default_data);
    try define_key(rt, mixed, symbol, number(2));
    const keys = try node_comparisons.get_own_non_index_properties(
        rt,
        state,
        mixed,
        node_comparisons.only_enumerable,
    );
    try testing.expectEqual(@as(u64, 2), try node_shared.array_length(rt, keys));
    const skipped = try node_comparisons.get_own_non_index_properties(
        rt,
        state,
        mixed,
        node_comparisons.only_enumerable | node_comparisons.skip_symbols,
    );
    try testing.expectEqual(@as(u64, 1), try node_shared.array_length(rt, skipped));
    const entry = try node_comparisons.destructure_entry(
        rt,
        try array_of(rt, &.{ text(rt, "k"), number(1) }),
    );
    try testing.expectEqualStrings("k", try text_of(rt, entry.key));
    try testing.expectEqual(@as(f64, 1), value_module.to_number_unchecked(entry.item));
    _ = node_comparisons.destructure_entry(rt, null_value) catch {
        const thrown = rt.pending_exception;
        rt.pending_exception = undefined_value;
        const message = try property(rt, thrown, "message");
        try testing.expectEqualStrings(
            "Cannot destructure property '0' of 'object null' as it is null.",
            try text_of(rt, message),
        );
    };
    const assert_function = try node_shared.state_get(rt, state, "assert");
    const asserted = try function.call(
        rt,
        assert_function,
        undefined_value,
        &.{value_module.true_value},
    );
    try testing.expectEqual(undefined_value, asserted);
    const assert_outcome = test_runtime.outcome_of(
        rt,
        function.call(rt, assert_function, undefined_value, &.{value_module.false_value}),
    );
    switch (assert_outcome) {
        .value => return error.TestExpectedThrow,
        .thrown => |thrown| {
            const message = try property(rt, thrown, "message");
            try testing.expectEqualStrings("Assertion failed", try text_of(rt, message));
        },
    }
    const error_value = try construct_global(rt, "Error", &.{text(rt, "boom")});
    try testing.expect(try node_comparisons.is_error_value(rt, state, error_value));
    try testing.expect(!try node_comparisons.is_error_value(rt, state, plain(rt, &.{})));
    try testing.expect(try node_comparisons.has_own(rt, state, mixed, text(rt, "note")));
    try testing.expect(!try node_comparisons.has_own(rt, state, mixed, text(rt, "missing")));
}

test "the value helpers follow the operators" {
    //
    // Strict equality, truthiness, the object type test, addition, subtraction and
    // the relational comparisons give the operators' results, and key reads and
    // writes convert their keys.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    try testing.expect(node_comparisons.strict_equal(rt, number(1), number(1)));
    try testing.expect(!node_comparisons.strict_equal(rt, number(1), text(rt, "1")));
    try testing.expect(node_comparisons.is_truthy(text(rt, "x")));
    try testing.expect(!node_comparisons.is_truthy(text(rt, "")));
    try testing.expect(node_comparisons.has_object_type(null_value));
    try testing.expect(node_comparisons.has_object_type(plain(rt, &.{})));
    try testing.expect(!node_comparisons.has_object_type(number(1)));
    const sum = try node_comparisons.add_values(rt, number(1), number(2));
    try testing.expectEqual(@as(f64, 3), value_module.to_number_unchecked(sum));
    const joined = try node_comparisons.add_values(rt, text(rt, "a"), text(rt, "b"));
    try testing.expectEqualStrings("ab", try text_of(rt, joined));
    const difference = try node_comparisons.subtract_values(rt, number(3), number(1));
    try testing.expectEqual(@as(f64, 2), value_module.to_number_unchecked(difference));
    try testing.expect(try node_comparisons.less_than_values(rt, number(1), number(2)));
    try testing.expect(try node_comparisons.greater_than_values(rt, number(2), number(1)));
    try testing.expect(try node_comparisons.less_equal_values(rt, number(1), number(1)));
    try testing.expect(try node_comparisons.greater_equal_values(rt, number(1), number(1)));
    const target = plain(rt, &.{text(rt, "x"), number(1)});
    try testing.expectEqual(
        @as(f64, 1),
        value_module.to_number_unchecked(try node_comparisons.get_key(rt, target, text(rt, "x"))),
    );
    try node_comparisons.set_key(rt, target, text(rt, "y"), number(2));
    try testing.expectEqual(
        @as(f64, 2),
        value_module.to_number_unchecked(try node_comparisons.get_named(rt, target, "y")),
    );
    try testing.expectEqual(@as(f64, 4), value_module.to_number_unchecked(
        node_comparisons.number_value(4),
    ));
}

test "deep nesting compares" {
    //
    // Objects nested a hundred deep match their counterparts and differ at the
    // bottom, through the recursion the comparison makes.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = try make_state(rt);
    var first = plain(rt, &.{text(rt, "value"), number(1)});
    var second = plain(rt, &.{text(rt, "value"), number(1)});
    var third = plain(rt, &.{text(rt, "value"), number(2)});
    var depth: u32 = 0;
    while (depth < 100) : (depth += 1) {
        first = plain(rt, &.{text(rt, "next"), first});
        second = plain(rt, &.{text(rt, "next"), second});
        third = plain(rt, &.{text(rt, "next"), third});
    }
    try testing.expect(try strict(rt, state, first, second));
    try testing.expect(!try strict(rt, state, first, third));
}
