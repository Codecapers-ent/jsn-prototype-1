//
// Tests of array.zig (the Array constructor and Array.prototype), through the shared test
// runtime.
//

const std = @import("std");
const function = @import("../function.zig");
const object = @import("../object.zig");
const object_layout = @import("../object-layout.zig");
const promise = @import("../promise.zig");
const runtime_state = @import("../runtime-state.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;

const call = test_runtime.call;
const number = test_runtime.number;
const undefined_value = value_module.undefined_value;
const true_value = value_module.true_value;
const false_value = value_module.false_value;

test "Array methods that read an array" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const array = try test_runtime.call_value(rt, "Array.of", undefined_value, &.{ number(3), number(1), number(2) });
    const truthy = test_runtime.lookup(rt, "Boolean");
    const max = test_runtime.lookup(rt, "Math.max");
    try test_runtime.expect_value(call(rt, "Array.isArray", undefined_value, &.{array}), true_value);
    try test_runtime.expect_value(call(rt, "Array.isArray", undefined_value, &.{number(1)}), false_value);
    try test_runtime.expect_number(call(rt, "Array.prototype.at", array, &.{number(-1)}), 2);
    try test_runtime.expect_value(call(rt, "Array.prototype.at", array, &.{number(9)}), undefined_value);
    try test_runtime.expect_text(rt, call(rt, "Array.prototype.join", array, &.{}), "3,1,2");
    try test_runtime.expect_text(rt, call(rt, "Array.prototype.join", array, &.{test_runtime.text(rt, "-")}), "3-1-2");
    try test_runtime.expect_text(rt, call(rt, "Array.prototype.toString", array, &.{}), "3,1,2");
    try test_runtime.expect_text(rt, call(rt, "Array.prototype.toLocaleString", array, &.{}), "3,1,2");
    try test_runtime.expect_value(call(rt, "Array.prototype.includes", array, &.{number(1)}), true_value);
    try test_runtime.expect_value(call(rt, "Array.prototype.includes", array, &.{number(7)}), false_value);
    try test_runtime.expect_number(call(rt, "Array.prototype.indexOf", array, &.{number(2)}), 2);
    try test_runtime.expect_number(call(rt, "Array.prototype.indexOf", array, &.{number(7)}), -1);
    try test_runtime.expect_number(call(rt, "Array.prototype.lastIndexOf", array, &.{number(3)}), 0);
    try test_runtime.expect_number(call(rt, "Array.prototype.lastIndexOf", array, &.{number(7)}), -1);
    try test_runtime.expect_value(call(rt, "Array.prototype.every", array, &.{truthy}), true_value);
    try test_runtime.expect_value(call(rt, "Array.prototype.some", array, &.{truthy}), true_value);
    try test_runtime.expect_number(call(rt, "Array.prototype.find", array, &.{truthy}), 3);
    try test_runtime.expect_number(call(rt, "Array.prototype.findIndex", array, &.{truthy}), 0);
    try test_runtime.expect_number(call(rt, "Array.prototype.findLast", array, &.{truthy}), 2);
    try test_runtime.expect_number(call(rt, "Array.prototype.findLastIndex", array, &.{truthy}), 2);
    try test_runtime.expect_number(call(rt, "Array.prototype.reduce", array, &.{max}), std.math.nan(f64));
    try test_runtime.expect_number(call(rt, "Array.prototype.reduceRight", array, &.{max}), std.math.nan(f64));
    try test_runtime.expect_value(call(rt, "Array.prototype.forEach", array, &.{max}), undefined_value);
    const callbacks = [_][]const u8{ "Array.prototype.every", "Array.prototype.some", "Array.prototype.find", "Array.prototype.findIndex", "Array.prototype.findLast", "Array.prototype.findLastIndex", "Array.prototype.forEach", "Array.prototype.map", "Array.prototype.filter", "Array.prototype.reduce", "Array.prototype.reduceRight", "Array.prototype.flatMap" };
    for (callbacks) |name| {
        try test_runtime.expect_thrown(rt, call(rt, name, array, &.{number(1)}), "TypeError");
    }
    const empty = try test_runtime.call_value(rt, "Array.of", undefined_value, &.{});
    try test_runtime.expect_thrown(rt, call(rt, "Array.prototype.reduce", empty, &.{max}), "TypeError");
    try test_runtime.expect_thrown(rt, call(rt, "Array.prototype.reduceRight", empty, &.{max}), "TypeError");
    try test_runtime.expect_thrown(rt, call(rt, "Array.prototype.join", undefined_value, &.{}), "TypeError");
}

test "Array methods that make new arrays" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const array = try test_runtime.call_value(rt, "Array.of", undefined_value, &.{ number(3), number(1), number(2) });
    const nested = try test_runtime.call_value(rt, "Array.of", undefined_value, &.{ array, number(4) });
    const truthy = test_runtime.lookup(rt, "Boolean");
    const join = "Array.prototype.join";
    const cases = [_]struct { method: []const u8, this: value_module.Value, arguments: []const value_module.Value, expected: []const u8 }{
        .{ .method = "Array.prototype.map", .this = array, .arguments = &.{truthy}, .expected = "true,true,true" },
        .{ .method = "Array.prototype.filter", .this = array, .arguments = &.{truthy}, .expected = "3,1,2" },
        .{ .method = "Array.prototype.slice", .this = array, .arguments = &.{number(1)}, .expected = "1,2" },
        .{ .method = "Array.prototype.concat", .this = array, .arguments = &.{ array, number(9) }, .expected = "3,1,2,3,1,2,9" },
        .{ .method = "Array.prototype.flat", .this = nested, .arguments = &.{}, .expected = "3,1,2,4" },
        .{ .method = "Array.prototype.flatMap", .this = array, .arguments = &.{truthy}, .expected = "true,true,true" },
        .{ .method = "Array.prototype.toReversed", .this = array, .arguments = &.{}, .expected = "2,1,3" },
        .{ .method = "Array.prototype.toSorted", .this = array, .arguments = &.{}, .expected = "1,2,3" },
        .{ .method = "Array.prototype.toSpliced", .this = array, .arguments = &.{ number(0), number(1) }, .expected = "1,2" },
        .{ .method = "Array.prototype.with", .this = array, .arguments = &.{ number(0), number(7) }, .expected = "7,1,2" },
        .{ .method = "Array.from", .this = undefined_value, .arguments = &.{array}, .expected = "3,1,2" },
    };
    for (cases) |entry| {
        const made = try test_runtime.call_value(rt, entry.method, entry.this, entry.arguments);
        try test_runtime.expect_text(rt, call(rt, join, made, &.{}), entry.expected);
    }
    try test_runtime.expect_thrown(rt, call(rt, "Array.prototype.with", array, &.{ number(5), number(1) }), "RangeError");
    try test_runtime.expect_thrown(rt, call(rt, "Array.prototype.toSorted", array, &.{number(1)}), "TypeError");
    try test_runtime.expect_thrown(rt, call(rt, "Array.from", undefined_value, &.{ array, number(1) }), "TypeError");
    const made = test_runtime.construct(rt, "Array", &.{number(2)});
    try test_runtime.expect_text(rt, call(rt, join, made.value, &.{}), ",");
    try test_runtime.expect_thrown(rt, test_runtime.construct(rt, "Array", &.{number(-1)}), "RangeError");
    const listed = try test_runtime.call_value(rt, "Array", undefined_value, &.{ number(1), number(2) });
    try test_runtime.expect_text(rt, call(rt, join, listed, &.{}), "1,2");
    for ([_][]const u8{ "Array.prototype.keys", "Array.prototype.values", "Array.prototype.entries" }) |name| {
        try testing.expect(value_module.is_object(try test_runtime.call_value(rt, name, array, &.{})));
    }
}

test "Array methods that change the array in place" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const array = try test_runtime.call_value(rt, "Array.of", undefined_value, &.{ number(3), number(1), number(2) });
    const join = "Array.prototype.join";
    try test_runtime.expect_number(call(rt, "Array.prototype.push", array, &.{number(4)}), 4);
    try test_runtime.expect_number(call(rt, "Array.prototype.pop", array, &.{}), 4);
    try test_runtime.expect_number(call(rt, "Array.prototype.unshift", array, &.{number(0)}), 4);
    try test_runtime.expect_number(call(rt, "Array.prototype.shift", array, &.{}), 0);
    _ = try test_runtime.call_value(rt, "Array.prototype.reverse", array, &.{});
    try test_runtime.expect_text(rt, call(rt, join, array, &.{}), "2,1,3");
    _ = try test_runtime.call_value(rt, "Array.prototype.sort", array, &.{});
    try test_runtime.expect_text(rt, call(rt, join, array, &.{}), "1,2,3");
    const removed = try test_runtime.call_value(rt, "Array.prototype.splice", array, &.{ number(1), number(1), number(8), number(9) });
    try test_runtime.expect_text(rt, call(rt, join, removed, &.{}), "2");
    try test_runtime.expect_text(rt, call(rt, join, array, &.{}), "1,8,9,3");
    _ = try test_runtime.call_value(rt, "Array.prototype.copyWithin", array, &.{ number(0), number(2) });
    try test_runtime.expect_text(rt, call(rt, join, array, &.{}), "9,3,9,3");
    _ = try test_runtime.call_value(rt, "Array.prototype.fill", array, &.{ number(0), number(1), number(3) });
    try test_runtime.expect_text(rt, call(rt, join, array, &.{}), "9,0,0,3");
    const empty = try test_runtime.call_value(rt, "Array.of", undefined_value, &.{});
    try test_runtime.expect_value(call(rt, "Array.prototype.pop", empty, &.{}), undefined_value);
    try test_runtime.expect_value(call(rt, "Array.prototype.shift", empty, &.{}), undefined_value);
    try test_runtime.expect_thrown(rt, call(rt, "Array.prototype.sort", array, &.{number(1)}), "TypeError");
    const frozen = try test_runtime.call_value(rt, "Object.freeze", undefined_value, &.{array});
    try test_runtime.expect_thrown(rt, call(rt, "Array.prototype.push", frozen, &.{number(1)}), "TypeError");
    try test_runtime.expect_thrown(rt, call(rt, "Array.prototype.pop", frozen, &.{}), "TypeError");
    _ = object;
}

test "Array.of and Array.from on another constructor, from array-likes and with a map function" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const join = "Array.prototype.join";
    const object_constructor = test_runtime.lookup(rt, "Object");
    const floor = test_runtime.lookup(rt, "Math.floor");
    const pair = try test_runtime.call_value(rt, "Array.of", undefined_value, &.{ number(1), number(2) });

    // Array.of.call(Object, 1, 2) and Array.from.call(Object, [1, 2]): array-likes, not arrays.
    const of_made = try test_runtime.call_value(rt, "Array.of", object_constructor, &.{ number(1), number(2) });
    try test_runtime.expect_value(call(rt, "Array.isArray", undefined_value, &.{of_made}), false_value);
    try test_runtime.expect_text(rt, call(rt, join, of_made, &.{}), "1,2");
    const from_made = try test_runtime.call_value(rt, "Array.from", object_constructor, &.{pair});
    try test_runtime.expect_value(call(rt, "Array.isArray", undefined_value, &.{from_made}), false_value);
    try test_runtime.expect_text(rt, call(rt, join, from_made, &.{}), "1,2");

    try test_runtime.expect_thrown(rt, call(rt, "Array.from", undefined_value, &.{undefined_value}), "TypeError");
    const halves = try test_runtime.call_value(rt, "Array.of", undefined_value, &.{ number(1.5), number(2.5) });
    try test_runtime.expect_text(rt, call(rt, join, try test_runtime.call_value(rt, "Array.from", undefined_value, &.{ halves, floor }), &.{}), "1,2");
    const like = object.create_plain_object(rt);
    try object.set_property(rt, like, object.key_from_bytes(rt, "length"), number(2));
    try object.set_property(rt, like, object.index_key(0), number(1.5));
    try object.set_property(rt, like, object.index_key(1), number(2.7));
    try test_runtime.expect_text(rt, call(rt, join, try test_runtime.call_value(rt, "Array.from", undefined_value, &.{ like, floor }), &.{}), "1,2");
    try test_runtime.expect_text(rt, call(rt, join, try test_runtime.call_value(rt, "Array.from", undefined_value, &.{like}), &.{}), "1.5,2.7");
    // A map function that throws (join with an undefined this) stops Array.from.
    try test_runtime.expect_thrown(rt, call(rt, "Array.from", undefined_value, &.{ pair, test_runtime.lookup(rt, join) }), "TypeError");

    // Symbol.species on the array's constructor: map with Object makes new Object(2), a Number
    // wrapper; a species that is not a constructor throws.
    const truthy = test_runtime.lookup(rt, "Boolean");
    const species_holder = object.create_plain_object(rt);
    try object.set_property(rt, species_holder, runtime_state.well_known_symbol(rt, .species), object_constructor);
    try object.set_property(rt, pair, object.key_from_bytes(rt, "constructor"), species_holder);
    const mapped = try test_runtime.call_value(rt, "Array.prototype.map", pair, &.{truthy});
    try test_runtime.expect_value(call(rt, "Array.isArray", undefined_value, &.{mapped}), false_value);
    try test_runtime.expect_text(rt, call(rt, "Object.prototype.toString", mapped, &.{}), "[object Number]");
    try testing.expectEqual(true_value, try object.get_property(rt, mapped, object.index_key(1)));
    try object.set_property(rt, species_holder, runtime_state.well_known_symbol(rt, .species), test_runtime.lookup(rt, "Math.max"));
    try test_runtime.expect_thrown(rt, call(rt, "Array.prototype.map", pair, &.{truthy}), "TypeError");
}

test "Array methods on holes, cycles, array-likes and edge arguments" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const join = "Array.prototype.join";
    const truthy = test_runtime.lookup(rt, "Boolean");

    // push on an array-like object.
    const like = object.create_plain_object(rt);
    try object.set_property(rt, like, object.key_from_bytes(rt, "length"), number(0));
    try test_runtime.expect_number(call(rt, "Array.prototype.push", like, &.{ number(1), number(2) }), 2);
    try test_runtime.expect_text(rt, call(rt, join, like, &.{}), "1,2");
    try test_runtime.expect_text(rt, call(rt, "Array.prototype.toString", object.create_plain_object(rt), &.{}), "[object Object]");

    // shift of one element; splice with one argument and with fewer items than it removes.
    const single = try test_runtime.call_value(rt, "Array.of", undefined_value, &.{number(5)});
    try test_runtime.expect_number(call(rt, "Array.prototype.shift", single, &.{}), 5);
    try test_runtime.expect_text(rt, call(rt, join, single, &.{}), "");
    const three = try test_runtime.call_value(rt, "Array.of", undefined_value, &.{ number(1), number(2), number(3) });
    try test_runtime.expect_text(rt, call(rt, join, try test_runtime.call_value(rt, "Array.prototype.splice", three, &.{number(1)}), &.{}), "2,3");
    try test_runtime.expect_text(rt, call(rt, join, three, &.{}), "1");
    const four = try test_runtime.call_value(rt, "Array.of", undefined_value, &.{ number(1), number(2), number(3), number(4) });
    try test_runtime.expect_text(rt, call(rt, join, try test_runtime.call_value(rt, "Array.prototype.splice", four, &.{ number(1), number(2) }), &.{}), "2,3");
    try test_runtime.expect_text(rt, call(rt, join, four, &.{}), "1,4");

    // An array that contains itself joins it as "".
    const cycle = try test_runtime.call_value(rt, "Array.of", undefined_value, &.{number(1)});
    _ = try test_runtime.call_value(rt, "Array.prototype.push", cycle, &.{cycle});
    try test_runtime.expect_text(rt, call(rt, join, cycle, &.{}), "1,");
    try test_runtime.expect_text(rt, call(rt, "Array.prototype.toLocaleString", cycle, &.{}), "1,");

    // reverse moves holes: [1, , ] becomes [ , , 1] and back.
    const holes = test_runtime.construct(rt, "Array", &.{number(3)}).value;
    try object.set_property(rt, holes, object.index_key(0), number(1));
    _ = try test_runtime.call_value(rt, "Array.prototype.reverse", holes, &.{});
    try test_runtime.expect_text(rt, call(rt, join, holes, &.{}), ",,1");
    try test_runtime.expect_value(call(rt, "Object.hasOwn", undefined_value, &.{ holes, number(0) }), false_value);
    _ = try test_runtime.call_value(rt, "Array.prototype.reverse", holes, &.{});
    try test_runtime.expect_text(rt, call(rt, join, holes, &.{}), "1,,");
    try test_runtime.expect_value(call(rt, "Object.hasOwn", undefined_value, &.{ holes, number(2) }), false_value);

    // Searches that find nothing, with a fromIndex, or on an empty array.
    const array = try test_runtime.call_value(rt, "Array.of", undefined_value, &.{ number(3), number(1), number(2) });
    try test_runtime.expect_number(call(rt, "Array.prototype.lastIndexOf", array, &.{ number(3), number(1) }), 0);
    try test_runtime.expect_number(call(rt, "Array.prototype.lastIndexOf", array, &.{ number(2), number(1) }), -1);
    const empty = try test_runtime.call_value(rt, "Array.of", undefined_value, &.{});
    try test_runtime.expect_value(call(rt, "Array.prototype.includes", empty, &.{number(1)}), false_value);
    const zeros = try test_runtime.call_value(rt, "Array.of", undefined_value, &.{ number(0), number(0) });
    try test_runtime.expect_value(call(rt, "Array.prototype.find", zeros, &.{truthy}), undefined_value);
    try test_runtime.expect_number(call(rt, "Array.prototype.findIndex", zeros, &.{truthy}), -1);
    try test_runtime.expect_value(call(rt, "Array.prototype.findLast", zeros, &.{truthy}), undefined_value);
    try test_runtime.expect_number(call(rt, "Array.prototype.findLastIndex", zeros, &.{truthy}), -1);
    try test_runtime.expect_value(call(rt, "Array.prototype.some", zeros, &.{truthy}), false_value);
}

test "Array sorting, copying and flattening edge cases" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const join = "Array.prototype.join";

    // sort puts undefined after the values and holes after undefined.
    const sparse = test_runtime.construct(rt, "Array", &.{number(4)}).value;
    try object.set_property(rt, sparse, object.index_key(0), number(3));
    try object.set_property(rt, sparse, object.index_key(1), undefined_value);
    try object.set_property(rt, sparse, object.index_key(2), number(1));
    _ = try test_runtime.call_value(rt, "Array.prototype.sort", sparse, &.{});
    try test_runtime.expect_text(rt, call(rt, join, sparse, &.{}), "1,3,,");
    try test_runtime.expect_value(call(rt, "Object.hasOwn", undefined_value, &.{ sparse, number(2) }), true_value);
    try test_runtime.expect_value(call(rt, "Object.hasOwn", undefined_value, &.{ sparse, number(3) }), false_value);

    // A comparator that calls every pair equal (Object.is gives false, that is 0) keeps the order.
    const array = try test_runtime.call_value(rt, "Array.of", undefined_value, &.{ number(3), number(1), number(2) });
    _ = try test_runtime.call_value(rt, "Array.prototype.sort", array, &.{test_runtime.lookup(rt, "Object.is")});
    try test_runtime.expect_text(rt, call(rt, join, array, &.{}), "3,1,2");
    const with_undefined = try test_runtime.call_value(rt, "Array.of", undefined_value, &.{ number(3), undefined_value, number(1) });
    const sorted = try test_runtime.call_value(rt, "Array.prototype.toSorted", with_undefined, &.{});
    try test_runtime.expect_text(rt, call(rt, join, sorted, &.{}), "1,3,");
    try test_runtime.expect_value(call(rt, "Array.prototype.at", sorted, &.{number(2)}), undefined_value);

    // copyWithin over an overlapping range copies from the end.
    const five = try test_runtime.call_value(rt, "Array.of", undefined_value, &.{ number(1), number(2), number(3), number(4), number(5) });
    _ = try test_runtime.call_value(rt, "Array.prototype.copyWithin", five, &.{ number(1), number(0) });
    try test_runtime.expect_text(rt, call(rt, join, five, &.{}), "1,1,2,3,4");

    // flatMap flattens a callback result that is an array: [5].flatMap(Array.of) is [5, 0, [5]].
    const single = try test_runtime.call_value(rt, "Array.of", undefined_value, &.{number(5)});
    const flattened = try test_runtime.call_value(rt, "Array.prototype.flatMap", single, &.{test_runtime.lookup(rt, "Array.of")});
    try test_runtime.expect_text(rt, call(rt, join, flattened, &.{}), "5,0,5");
    try test_runtime.expect_number(call(rt, "Array.prototype.at", flattened, &.{number(1)}), 0);

    // toSpliced with one argument, and with a start, a count and an item.
    try test_runtime.expect_text(rt, call(rt, join, try test_runtime.call_value(rt, "Array.prototype.toSpliced", array, &.{number(1)}), &.{}), "3");
    try test_runtime.expect_text(rt, call(rt, join, try test_runtime.call_value(rt, "Array.prototype.toSpliced", array, &.{ number(1), number(1), number(9) }), &.{}), "3,9,2");
}

//
// A constructor that ignores its arguments and makes an ordinary object that can't take new
// properties.
//
fn make_sealed_target(rt: *runtime_state.Runtime, callee: value_module.Value, this: value_module.Value, argument_count: u64, arguments: [*]const value_module.Value, new_target: value_module.Value) callconv(.c) value_module.Value {
    _ = .{ callee, this, argument_count, arguments, new_target };
    const made = object.create_plain_object(rt);
    _ = object.prevent_extensions(rt, made) catch unreachable;
    return made;
}

test "Array methods throw when the species result can't take an element" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const sealed = function.create_native_function(rt, &make_sealed_target, function.native_name(rt, "Sealed"), 0, .{ .constructor = true });
    const species_holder = object.create_plain_object(rt);
    try object.set_property(rt, species_holder, runtime_state.well_known_symbol(rt, .species), sealed);
    const pair = try test_runtime.call_value(rt, "Array.of", undefined_value, &.{ number(1), number(2) });
    try object.set_property(rt, pair, object.key_from_bytes(rt, "constructor"), species_holder);

    // map, filter, slice, splice, concat, flat and flatMap all define on the species result.
    const identity = test_runtime.lookup(rt, "Number");
    try test_runtime.expect_thrown(rt, call(rt, "Array.prototype.map", pair, &.{identity}), "TypeError");
    try test_runtime.expect_thrown(rt, call(rt, "Array.prototype.filter", pair, &.{identity}), "TypeError");
    try test_runtime.expect_thrown(rt, call(rt, "Array.prototype.slice", pair, &.{}), "TypeError");
    try test_runtime.expect_thrown(rt, call(rt, "Array.prototype.concat", pair, &.{}), "TypeError");
    try test_runtime.expect_thrown(rt, call(rt, "Array.prototype.flat", pair, &.{}), "TypeError");
    try test_runtime.expect_thrown(rt, call(rt, "Array.prototype.flatMap", pair, &.{identity}), "TypeError");
    try test_runtime.expect_thrown(rt, call(rt, "Array.prototype.splice", pair, &.{ number(0), number(1) }), "TypeError");

    // Array.of and Array.from on that constructor throw too.
    try test_runtime.expect_thrown(rt, call(rt, "Array.of", sealed, &.{number(1)}), "TypeError");
    try test_runtime.expect_thrown(rt, call(rt, "Array.from", sealed, &.{pair}), "TypeError");

    // flat and flatMap use the species constructor and keep counting across nested arrays.
    try object.set_property(rt, species_holder, runtime_state.well_known_symbol(rt, .species), test_runtime.lookup(rt, "Object"));
    const nested = try test_runtime.call_value(rt, "Array.of", undefined_value, &.{ pair, number(3) });
    const flat = try test_runtime.call_value(rt, "Array.prototype.flat", nested, &.{});
    try test_runtime.expect_value(call(rt, "Array.isArray", undefined_value, &.{flat}), true_value);
    try test_runtime.expect_number(call(rt, "Array.prototype.at", flat, &.{number(2)}), 3);
    const species_flat = try test_runtime.call_value(rt, "Array.prototype.flat", pair, &.{});
    try test_runtime.expect_value(call(rt, "Array.isArray", undefined_value, &.{species_flat}), false_value);
    try testing.expectEqual(number(2), try object.get_property(rt, species_flat, object.index_key(1)));
}

test "Array push, sort, length and isArray follow the specification's order" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;

    // A read-only index 0 on Array.prototype makes push onto an empty array throw, as the
    // assignment must go through the prototype.
    const array_prototype = runtime_state.intrinsic(rt, .array_prototype);
    const read_only = object.data_descriptor(number(7), 0);
    try object.define_property_or_throw(rt, array_prototype, object.index_key(0), &read_only);
    const empty = try test_runtime.call_value(rt, "Array.of", undefined_value, &.{});
    try test_runtime.expect_thrown(rt, call(rt, "Array.prototype.push", empty, &.{number(1)}), "TypeError");
    try test_runtime.expect_number(test_runtime.outcome_of(rt, object.get_property(rt, empty, object.key_from_bytes(rt, "length"))), 0);
    // push with no items still sets the length, which a frozen array refuses.
    _ = try test_runtime.call_value(rt, "Object.freeze", undefined_value, &.{empty});
    try test_runtime.expect_thrown(rt, call(rt, "Array.prototype.push", empty, &.{}), "TypeError");
    // Past index 0 the fast path appends as before.
    const filled = try test_runtime.call_value(rt, "Array.of", undefined_value, &.{number(1)});
    try test_runtime.expect_number(call(rt, "Array.prototype.push", filled, &.{ number(2), number(3) }), 3);

    // sort on a length of 1 returns the object without reading its element.
    const like = object.create_plain_object(rt);
    try object.set_property(rt, like, object.key_from_bytes(rt, "length"), number(1));
    try test_runtime.expect_value(call(rt, "Array.prototype.sort", like, &.{}), like);

    // A bad length throws a RangeError before the descriptor is checked.
    const descriptor = object.create_plain_object(rt);
    try object.set_property(rt, descriptor, object.key_from_bytes(rt, "value"), number(-1));
    try object.set_property(rt, descriptor, object.key_from_bytes(rt, "configurable"), true_value);
    try test_runtime.expect_thrown(rt, call(rt, "Object.defineProperty", undefined_value, &.{ filled, test_runtime.text(rt, "length"), descriptor }), "RangeError");

    // Array.isArray and concat throw on a revoked proxy.
    const pair = try test_runtime.call_value(rt, "Proxy.revocable", undefined_value, &.{ filled, object.create_plain_object(rt) });
    const proxy = try object.get_property(rt, pair, object.key_from_bytes(rt, "proxy"));
    try test_runtime.expect_value(call(rt, "Array.isArray", undefined_value, &.{proxy}), true_value);
    const revoke = try object.get_property(rt, pair, object.key_from_bytes(rt, "revoke"));
    _ = try function.call(rt, revoke, undefined_value, &.{});
    try test_runtime.expect_thrown(rt, call(rt, "Array.isArray", undefined_value, &.{proxy}), "TypeError");
    try test_runtime.expect_thrown(rt, call(rt, "Array.prototype.concat", filled, &.{proxy}), "TypeError");
    try testing.expect(!object.is_array(proxy));
}

//
// Runs the promise jobs and returns the state of a promise.
//
fn settle(rt: *@import("../runtime-state.zig").Runtime, made: value_module.Value) !u64 {
    try testing.expectEqual(@as(?value_module.Value, null), promise.run_jobs(rt));
    return promise.promise_of(made).state;
}

test "Array.fromAsync reads iterables, async iterables and array-likes" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const join = "Array.prototype.join";
    const state = object_layout.promise_state;
    const floor = test_runtime.lookup(rt, "Math.floor");
    const halves = try test_runtime.call_value(rt, "Array.of", undefined_value, &.{ number(1.5), number(2.5) });
    const like = object.create_plain_object(rt);
    try object.set_property(rt, like, object.key_from_bytes(rt, "length"), number(2));
    try object.set_property(rt, like, object.index_key(0), number(1.5));
    try object.set_property(rt, like, object.index_key(1), number(2.7));
    // An array whose Symbol.asyncIterator is Array.prototype.values: next() gives plain results.
    const async_items = try test_runtime.call_value(rt, "Array.of", undefined_value, &.{ number(7), number(8) });
    try object.set_property(rt, async_items, runtime_state.well_known_symbol(rt, .async_iterator), test_runtime.lookup(rt, "Array.prototype.values"));
    const cases = [_]struct { arguments: []const value_module.Value, expected: []const u8 }{
        .{ .arguments = &.{halves}, .expected = "1.5,2.5" },
        .{ .arguments = &.{ halves, floor }, .expected = "1,2" },
        .{ .arguments = &.{like}, .expected = "1.5,2.7" },
        .{ .arguments = &.{ like, floor }, .expected = "1,2" },
        .{ .arguments = &.{async_items}, .expected = "7,8" },
        .{ .arguments = &.{ async_items, floor }, .expected = "7,8" },
    };
    for (cases) |entry| {
        const made = try test_runtime.call_value(rt, "Array.fromAsync", undefined_value, entry.arguments);
        try testing.expectEqual(state.fulfilled, try settle(rt, made));
        try test_runtime.expect_text(rt, call(rt, join, promise.promise_of(made).result, &.{}), entry.expected);
    }

    // Rejections: no input, a map function that is not callable or throws, a rejected element.
    const one = try test_runtime.call_value(rt, "Array.of", undefined_value, &.{number(1)});
    const throwing = test_runtime.lookup(rt, join);
    const refused = try test_runtime.call_value(rt, "Promise.reject", test_runtime.lookup(rt, "Promise"), &.{number(5)});
    const with_refused = try test_runtime.call_value(rt, "Array.of", undefined_value, &.{refused});
    const failures = [_][]const value_module.Value{
        &.{undefined_value},
        &.{ one, number(1) },
        &.{ one, throwing },
        &.{ async_items, throwing },
    };
    for (failures) |arguments| {
        const made = try test_runtime.call_value(rt, "Array.fromAsync", undefined_value, arguments);
        try testing.expectEqual(state.rejected, try settle(rt, made));
        try test_runtime.expect_text(rt, call(rt, "Object.prototype.toString", promise.promise_of(made).result, &.{}), "[object Error]");
        promise.untrack_rejection(rt, made);
    }
    const made = try test_runtime.call_value(rt, "Array.fromAsync", undefined_value, &.{with_refused});
    try testing.expectEqual(state.rejected, try settle(rt, made));
    try testing.expectEqual(@as(f64, 5), value_module.to_number_unchecked(promise.promise_of(made).result));
    promise.untrack_rejection(rt, made);
    rt.unhandled_rejections.clearRetainingCapacity();
}

test "Array.fromAsync constructs `this` and closes the iterator when the map function throws" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const state = object_layout.promise_state;
    const length_key = object.key_from_bytes(rt, "length");

    // With Object as `this`, the result is an object, not an array, with its length set.
    const items = try test_runtime.call_value(rt, "Array.of", undefined_value, &.{ number(3), number(4) });
    const made = try test_runtime.call_value(rt, "Array.fromAsync", test_runtime.lookup(rt, "Object"), &.{items});
    try testing.expectEqual(state.fulfilled, try settle(rt, made));
    const result = promise.promise_of(made).result;
    try testing.expect(!object.is_array(result));
    try testing.expectEqual(number(2), try object.get_property(rt, result, length_key));
    try testing.expectEqual(number(4), try object.get_property(rt, result, object.index_key(1)));

    // A sync iterator whose return is Array.prototype.push, which sets its length to 0.
    const values = try test_runtime.call_value(rt, "Array.prototype.values", items, &.{});
    try object.set_property(rt, values, runtime_state.name_value(rt, .@"return"), test_runtime.lookup(rt, "Array.prototype.push"));
    const iterable = object.create_plain_object(rt);
    const returns_values = try test_runtime.call_value(rt, "Function.prototype.bind", test_runtime.lookup(rt, "Object"), &.{ undefined_value, values });
    try object.set_property(rt, iterable, runtime_state.well_known_symbol(rt, .iterator), returns_values);
    const throwing = test_runtime.lookup(rt, "Array.prototype.join");
    const failed = try test_runtime.call_value(rt, "Array.fromAsync", undefined_value, &.{ iterable, throwing });
    try testing.expectEqual(state.rejected, try settle(rt, failed));
    try testing.expectEqual(number(0), try object.get_property(rt, values, length_key));
    promise.untrack_rejection(rt, failed);
    rt.unhandled_rejections.clearRetainingCapacity();
}
