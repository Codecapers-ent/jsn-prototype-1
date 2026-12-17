//
// Tests node-querystring.zig: the QueryString object's functions, their names,
// lengths and order, escaping and unescaping over code units including lone
// surrogates, stringify conversions and custom encode functions, and parse over its
// fast and general scans with maxKeys, custom separators and custom decoders,
// against a full runtime with a Buffer standing in for node:buffer's. The Buffer
// standing in makes Uint8Arrays with slice and toString methods of their own, so a
// test reads the bytes unescapeBuffer gave and the text its toString gives.
//

const std = @import("std");
const node_querystring = @import("node-querystring.zig");
const array = @import("../array.zig");
const bigint = @import("../bigint.zig");
const conversions = @import("../conversions.zig");
const define = @import("define.zig");
const errors = @import("../errors.zig");
const function = @import("../function.zig");
const node_shared = @import("node-shared.zig");
const object = @import("../object.zig");
const property_table = @import("../property-table.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const symbol = @import("../symbol.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const Runtime = runtime_state.Runtime;
const Value = value_module.Value;
const undefined_value = value_module.undefined_value;

//
// Returns property `name` of `target`, failing the test when reading it throws.
//
fn property(rt: *Runtime, target: Value, name: []const u8) !Value {
    if (name.len == 0) {
        const key = object.key_from_bytes(rt, name);
        return conversions.get_value_property(rt, target, key);
    }
    return node_shared.property(rt, target, name);
}

//
// Returns a string value for Latin-1 text.
//
fn text(rt: *Runtime, bytes: []const u8) Value {
    return node_shared.text_value(rt, bytes);
}

//
// Returns a number value.
//
fn number(value: f64) Value {
    return value_module.from_number(value);
}

//
// Checks that `value` is a string with the Latin-1 text `expected`.
//
fn expect_text(rt: *Runtime, value: Value, expected: []const u8) !void {
    try testing.expect(value_module.is_string(value));
    try testing.expect(string.equals_latin1(rt, value, expected));
}

//
// Checks that `value` is a string with the code units `expected`.
//
fn expect_units(rt: *Runtime, value: Value, expected: []const u16) !void {
    try testing.expect(value_module.is_string(value));
    const wanted = string.string_from_utf16(rt, expected);
    try testing.expect(string.equals(rt, value, wanted));
}

//
// Returns element `index` of `target` as a number, failing the test when reading it
// throws.
//
fn byte_at(rt: *Runtime, target: Value, index: usize) !u8 {
    const value = try object.get_property(rt, target, object.index_key(@intCast(index)));
    const held = try conversions.to_number(rt, value);
    return @intCast(@as(i64, @intFromFloat(held)));
}

//
// Assigns byte `value` to element `index` of `target`, failing the test when the
// assignment throws.
//
fn set_byte(rt: *Runtime, target: Value, index: usize, value: u8) !void {
    const key = object.index_key(@intCast(index));
    try object.set_property(rt, target, key, number(@floatFromInt(value)));
}

//
// Checks that `value` holds the bytes `expected`, by its length and elements.
//
fn expect_bytes(rt: *Runtime, value: Value, expected: []const u8) !void {
    const length = try property(rt, value, "length");
    try testing.expectEqual(@as(f64, @floatFromInt(expected.len)), try conversions.to_number(
        rt,
        length,
    ));
    for (expected, 0..) |byte, index| {
        try testing.expectEqual(byte, try byte_at(rt, value, index));
    }
}

//
// Makes a Uint8Array of `size` bytes with slice and toString methods of its own, as
// a Buffer has them on its prototype.
//
fn make_bytes(rt: *Runtime, state: Value, size: usize) !Value {
    const uint8_array = try node_shared.read_global(rt, "Uint8Array");
    const size_value = number(@floatFromInt(size));
    const made = try function.construct(rt, uint8_array, &.{size_value}, uint8_array);
    const attributes = property_table.attribute.writable | property_table.attribute.configurable;
    const slice = node_shared.make_plain_function(rt, buffer_slice_body, "slice", 2, state);
    node_shared.define_data(rt, made, "slice", slice, attributes);
    const to_string = node_shared.make_plain_function(
        rt,
        buffer_to_string_body,
        "toString",
        0,
        state,
    );
    node_shared.define_data(rt, made, "toString", to_string, attributes);
    return made;
}

//
// Buffer.from standing in for node:buffer's: the low byte of each code unit of a
// string, or each element of an array-like value as a byte.
//
fn buffer_from_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    const input = define.argument(call, 0);
    if (value_module.is_string(input)) {
        const units = string.units_of(rt, input);
        const length = string.units_length(units);
        const made = try make_bytes(rt, state, length);
        for (0..length) |index| {
            const code_unit = string.unit_at(units, index);
            try set_byte(rt, made, index, @intCast(code_unit & 0xFF));
        }
        return made;
    }
    if (value_module.is_object(input)) {
        const length_value = try node_shared.property(rt, input, "length");
        const length: usize = @intFromFloat(try conversions.to_length(rt, length_value));
        const made = try make_bytes(rt, state, length);
        for (0..length) |index| {
            const key = object.index_key(@intCast(index));
            const element = try object.get_property(rt, input, key);
            const held = try conversions.to_number(rt, element);
            var byte: u8 = 0;
            if (!std.math.isNan(held)) {
                byte = @intCast(@as(i64, @intFromFloat(@mod(held, 256))));
            }
            try set_byte(rt, made, index, byte);
        }
        return made;
    }
    return errors.throw_type_error(rt, "The first argument must be of type string");
}

//
// Buffer.allocUnsafe standing in for node:buffer's: a zeroed byte array of the size
// given, where the real one leaves its bytes as the pool left them.
//
fn buffer_alloc_unsafe_body(
    rt: *Runtime,
    call: *const define.NativeCall,
) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    const size = try conversions.to_number(rt, define.argument(call, 0));
    return make_bytes(rt, state, @intFromFloat(size));
}

//
// The slice method of a byte array the Buffer standing in made: a byte array of the
// elements from the first argument to the second.
//
fn buffer_slice_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const state = node_shared.state_of(call);
    const start: usize = @intFromFloat(try conversions.to_number(rt, define.argument(call, 0)));
    const end: usize = @intFromFloat(try conversions.to_number(rt, define.argument(call, 1)));
    const made = try make_bytes(rt, state, end - start);
    for (start..end) |index| {
        try set_byte(rt, made, index - start, try byte_at(rt, call.this, index));
    }
    return made;
}

//
// The toString method of a byte array the Buffer standing in made: its bytes decoded
// as UTF-8, a byte starting no valid sequence becoming the replacement character, as
// Buffer's toString gives for the bytes these tests decode.
//
fn buffer_to_string_body(
    rt: *Runtime,
    call: *const define.NativeCall,
) runtime_state.Thrown!Value {
    const length_value = try node_shared.property(rt, call.this, "length");
    const length: usize = @intFromFloat(try conversions.to_number(rt, length_value));
    const gpa = runtime_state.system_allocator(rt);
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(gpa);

    for (0..length) |index| {
        bytes.append(gpa, try byte_at(rt, call.this, index)) catch {
            runtime_state.fatal(rt, "Fatal: the runtime ran out of memory.");
        };
    }
    return string.string_from_wtf8(rt, bytes.items);
}

//
// Makes the Buffer standing in for node:buffer's, with from and allocUnsafe.
//
fn make_buffer(rt: *Runtime, state: Value) Value {
    const buffer = object.create_plain_object(rt);
    const from = node_shared.make_plain_function(rt, buffer_from_body, "from", 2, state);
    node_shared.define_data(rt, buffer, "from", from, property_table.attribute.default_data);
    const alloc = node_shared.make_plain_function(
        rt,
        buffer_alloc_unsafe_body,
        "allocUnsafe",
        1,
        state,
    );
    const attributes = property_table.attribute.default_data;
    node_shared.define_data(rt, buffer, "allocUnsafe", alloc, attributes);
    return buffer;
}

//
// Makes the module state the way evaluate_querystring does, with the Buffer standing
// in, and returns the QueryString object.
//
fn make_querystring(rt: *Runtime) Value {
    const state = node_shared.make_state(rt);
    node_shared.state_set(rt, state, "Buffer", make_buffer(rt, state));
    return node_querystring.create_querystring(rt, state);
}

//
// Calls function `target` with `arguments` and no `this`, failing the test when the
// call throws.
//
fn call_function(rt: *Runtime, target: Value, arguments: []const Value) !Value {
    return function.call(rt, target, undefined_value, arguments);
}

//
// Calls the QueryString function `name` with `arguments`, failing the test when the
// call throws.
//
fn call_named(
    rt: *Runtime,
    query_string: Value,
    name: []const u8,
    arguments: []const Value,
) !Value {
    const target = try property(rt, query_string, name);
    return call_function(rt, target, arguments);
}

//
// Makes a recording state for a custom function a test hands over, with its call
// count at zero.
//
fn make_recorded(rt: *Runtime) Value {
    const recorded = node_shared.make_state(rt);
    node_shared.state_set(rt, recorded, "count", number(0));
    return recorded;
}

//
// Records a call in the recording state: the count up by one and the first two
// arguments under last and lastSecond.
//
fn record_call(rt: *Runtime, call: *const define.NativeCall) !void {
    const recorded = node_shared.state_of(call);
    const count = try node_shared.state_get(rt, recorded, "count");
    const held = try conversions.to_number(rt, count);
    node_shared.state_set(rt, recorded, "count", number(held + 1));
    node_shared.state_set(rt, recorded, "last", define.argument(call, 0));
    node_shared.state_set(rt, recorded, "lastSecond", define.argument(call, 1));
}

//
// Returns how many calls the recording state recorded.
//
fn recorded_count(rt: *Runtime, recorded: Value) !f64 {
    const count = try node_shared.state_get(rt, recorded, "count");
    return conversions.to_number(rt, count);
}

//
// A custom encode or decode function: records the call and gives its argument in
// brackets.
//
fn bracket_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    try record_call(rt, call);
    const given = try conversions.to_string(rt, define.argument(call, 0));
    const opened = try string.concat(rt, text(rt, "["), given);
    return string.concat(rt, opened, text(rt, "]"));
}

//
// A custom escape, unescape, encode or decode function: records the call and gives
// its argument after "custom:".
//
fn prefix_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    try record_call(rt, call);
    const given = try conversions.to_string(rt, define.argument(call, 0));
    return string.concat(rt, text(rt, "custom:"), given);
}

//
// A custom decoder that records the call and throws, so decodeStr falls back.
//
fn throwing_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    try record_call(rt, call);
    return errors.throw_type_error(rt, "custom decoder failed");
}

//
// A custom encode function giving a number, so stringify adds a number where it
// expected text.
//
fn number_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    try record_call(rt, call);
    return number(123);
}

//
// A custom unescapeBuffer: records the call and gives a string, whose toString gives
// itself, so a test reads that qsUnescape called it and what with.
//
fn buffer_text_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    try record_call(rt, call);
    return text(rt, "from-custom-buffer");
}

//
// A custom decoder giving "k" for the key "a" and null for every value, so a
// repeated key reads pop of null.
//
fn null_value_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    try record_call(rt, call);
    const given = define.argument(call, 0);
    if (value_module.is_string(given) and string.equals_latin1(rt, given, "a")) {
        return text(rt, "k");
    }
    return value_module.null_value;
}

//
// A toString method giving "a b", for the object coercion tests.
//
fn to_string_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    _ = call;
    return text(rt, "a b");
}

//
// A toString method giving the empty string, for a separator converting to no units.
//
fn empty_to_string_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    _ = call;
    return text(rt, "");
}

//
// An indexOf method giving zero, for a non-string unescapeBuffer input.
//
fn index_of_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    try record_call(rt, call);
    return number(0);
}

//
// A charCodeAt method giving the code unit of "%41" at the index given, for a
// non-string unescapeBuffer input.
//
fn char_code_at_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    const index: usize = @intFromFloat(try conversions.to_number(rt, define.argument(call, 0)));
    const units = [_]u16{ '%', '4', '1' };
    return number(@floatFromInt(units[index]));
}

//
// A getter giving the recording state's first value on its first read and its second
// value after that, so a test reads how many times a property was read and which
// read was taken.
//
fn changing_getter_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    try record_call(rt, call);
    const recorded = node_shared.state_of(call);
    const count = try recorded_count(rt, recorded);
    if (count == 1) {
        return node_shared.state_get(rt, recorded, "first");
    }
    return node_shared.state_get(rt, recorded, "second");
}

//
// An Object.keys standing in: gives an array holding only "z", whatever object it is
// given, so a test reads that stringify read the global Object at call time.
//
fn keys_body(rt: *Runtime, call: *const define.NativeCall) runtime_state.Thrown!Value {
    try record_call(rt, call);
    return array.create_array_from(rt, &.{text(rt, "z")});
}

//
// Makes a custom function with `body`, recording into `recorded`.
//
fn custom_function(
    rt: *Runtime,
    body: define.NativeBody,
    name: []const u8,
    length: u32,
    recorded: Value,
) Value {
    return node_shared.make_plain_function(rt, body, name, length, recorded);
}

//
// Makes a plain object holding the named values, enumerable as an object literal
// makes them.
//
fn make_object(rt: *Runtime, pairs: []const struct { name: []const u8, value: Value }) Value {
    const made = object.create_plain_object(rt);
    for (pairs) |pair| {
        const attributes = property_table.attribute.default_data;
        if (pair.name.len == 0) {
            const key = object.key_from_bytes(rt, pair.name);
            object.define_property_with_attributes(rt, made, key, pair.value, attributes);
        } else {
            node_shared.define_data(rt, made, pair.name, pair.value, attributes);
        }
    }
    return made;
}

//
// Makes an array holding `values`.
//
fn make_array_of(rt: *Runtime, values: []const Value) Value {
    return array.create_array_from(rt, values);
}

//
// Checks that the own enumerable string keys of `target`, in Object.keys order, are
// `expected`.
//
fn expect_keys(rt: *Runtime, target: Value, expected: []const []const u8) !void {
    const object_global = try node_shared.read_global(rt, "Object");
    const keys = try node_shared.call_method(rt, object_global, "keys", &.{target});
    const length = try property(rt, keys, "length");
    try testing.expectEqual(
        @as(f64, @floatFromInt(expected.len)),
        try conversions.to_number(rt, length),
    );
    for (expected, 0..) |name, index| {
        const key = try object.get_property(rt, keys, object.index_key(@intCast(index)));
        try expect_text(rt, key, name);
    }
}

//
// Checks that property `name` of the parse result `target` is the text `expected`.
//
fn expect_entry(rt: *Runtime, target: Value, name: []const u8, expected: []const u8) !void {
    try expect_text(rt, try property(rt, target, name), expected);
}

test "the QueryString object holds its functions in node's order with node's names" {
    //
    // The default object is a plain object whose own keys are unescapeBuffer,
    // unescape, escape, stringify, encode, parse and decode in that order, each
    // writable, enumerable and configurable, encode the stringify function and
    // decode the parse function, with the names and lengths the function
    // declarations in the JavaScript module gave them, qsUnescape and qsEscape
    // included. Each function is constructible, as a function declaration is, and
    // works extracted from the object.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const query_string = make_querystring(rt);
    const prototype = try object.get_prototype_of(rt, query_string);
    const object_prototype = runtime_state.intrinsic(rt, .object_prototype);
    try testing.expectEqual(object_prototype, prototype);
    const names = [_][]const u8{
        "unescapeBuffer", "unescape", "escape", "stringify", "encode", "parse", "decode",
    };
    try expect_keys(rt, query_string, &names);
    const function_names = [_][]const u8{
        "unescapeBuffer", "qsUnescape", "qsEscape", "stringify", "stringify", "parse", "parse",
    };
    const lengths = [_]f64{ 2, 2, 1, 4, 4, 4, 4 };
    for (names, function_names, lengths) |name, function_name, length| {
        var descriptor: object.PropertyDescriptor = .{};
        const key = define.key_of(rt, name);
        const found = try object.get_own_property(rt, query_string, key, &descriptor);
        try testing.expect(found);
        const field = object.descriptor_field;
        const wanted = field.writable | field.enumerable | field.configurable;
        try testing.expectEqual(wanted, descriptor.fields & wanted);
        const target = descriptor.value;
        try testing.expect(object.is_callable(target));
        try expect_text(rt, try property(rt, target, "name"), function_name);
        const held_length = try property(rt, target, "length");
        try testing.expectEqual(length, try conversions.to_number(rt, held_length));
        try testing.expect(object.is_constructor(target));
        const function_prototype = try property(rt, target, "prototype");
        try testing.expect(value_module.is_object(function_prototype));
    }
    const stringify = try property(rt, query_string, "stringify");
    try testing.expectEqual(stringify, try property(rt, query_string, "encode"));
    const parse = try property(rt, query_string, "parse");
    try testing.expectEqual(parse, try property(rt, query_string, "decode"));
    const made = try function.construct(rt, parse, &.{text(rt, "a=b")}, parse);
    try testing.expect(value_module.is_object(made));
    try expect_entry(rt, made, "a", "b");
    const escape_function = try property(rt, query_string, "escape");
    const escaped = try function.call(rt, escape_function, number(42), &.{text(rt, "a b")});
    try expect_text(rt, escaped, "a%20b");
}

test "escape encodes by code unit, lone surrogates included" {
    //
    // The units node's noEscape table keeps stay, every other ASCII unit becomes a
    // percent escape, Latin-1 and wider units become the percent escapes of their
    // UTF-8 bytes, and a surrogate unit takes the unit after it as its pair's second
    // half whatever that unit is.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const query_string = make_querystring(rt);
    const cases = [_]struct { input: []const u8, expected: []const u8 }{
        .{ .input = "", .expected = "" },
        .{ .input = "abcXYZ019", .expected = "abcXYZ019" },
        .{ .input = "!'()*-._~", .expected = "!'()*-._~" },
        .{ .input = " /?#[]@!$&+,;=<>\"%\\^`{|}",
            .expected = "%20%2F%3F%23%5B%5D%40!%24%26%2B%2C%3B%3D%3C%3E%22%25%5C%5E%60%7B%7C%7D" },
        .{ .input = "\x00\x01\x1f\x7f", .expected = "%00%01%1F%7F" },
    };
    for (cases) |case| {
        const made = try call_named(rt, query_string, "escape", &.{text(rt, case.input)});
        try expect_text(rt, made, case.expected);
    }
    const wide_cases = [_]struct { units: []const u16, expected: []const u8 }{
        .{ .units = &.{0xE9}, .expected = "%C3%A9" },
        .{ .units = &.{0x80}, .expected = "%C2%80" },
        .{ .units = &.{0xFF}, .expected = "%C3%BF" },
        .{ .units = &.{0x100}, .expected = "%C4%80" },
        .{ .units = &.{0x20AC}, .expected = "%E2%82%AC" },
        .{ .units = &.{ 0xD83D, 0xDE00 }, .expected = "%F0%9F%98%80" },
        .{ .units = &.{ 0xD800, 'x' }, .expected = "%F0%90%81%B8" },
        .{ .units = &.{ 0xDC00, 0xD800 }, .expected = "%F0%90%80%80" },
        .{ .units = &.{ 'a', 0xE9, 'b' }, .expected = "a%C3%A9b" },
    };
    for (wide_cases) |case| {
        const input = string.string_from_utf16(rt, case.units);
        const made = try call_named(rt, query_string, "escape", &.{input});
        try expect_text(rt, made, case.expected);
    }
    const kept = try call_named(rt, query_string, "escape", &.{text(rt, "kept-as.is")});
    try expect_text(rt, kept, "kept-as.is");
}

test "escape converts its argument and throws ERR_INVALID_URI at a trailing surrogate" {
    //
    // A number, boolean, undefined and BigInt convert by adding the empty string, an
    // object and null through String, and a symbol throws. A surrogate unit with no
    // unit after it throws a URIError with the message "URI malformed" and an own
    // enumerable code of "ERR_INVALID_URI".
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const query_string = make_querystring(rt);
    try expect_text(rt, try call_named(rt, query_string, "escape", &.{number(123)}), "123");
    const true_text = try call_named(rt, query_string, "escape", &.{value_module.true_value});
    try expect_text(rt, true_text, "true");
    const undefined_text = try call_named(rt, query_string, "escape", &.{undefined_value});
    try expect_text(rt, undefined_text, "undefined");
    const null_text = try call_named(rt, query_string, "escape", &.{value_module.null_value});
    try expect_text(rt, null_text, "null");
    const big = bigint.from_integer(rt, 123);
    try expect_text(rt, try call_named(rt, query_string, "escape", &.{big}), "123");
    const pair = make_array_of(rt, &.{ text(rt, "a"), text(rt, "b") });
    try expect_text(rt, try call_named(rt, query_string, "escape", &.{pair}), "a%2Cb");
    const recorded = make_recorded(rt);
    const custom = object.create_plain_object(rt);
    const to_string = custom_function(rt, to_string_body, "toString", 0, recorded);
    const data_attributes = property_table.attribute.default_data;
    node_shared.define_data(rt, custom, "toString", to_string, data_attributes);
    try expect_text(rt, try call_named(rt, query_string, "escape", &.{custom}), "a%20b");
    const string_global = try node_shared.read_global(rt, "String");
    const wrapped = try function.construct(rt, string_global, &.{text(rt, "a b")}, string_global);
    try expect_text(rt, try call_named(rt, query_string, "escape", &.{wrapped}), "a%20b");
    const escape_function = try property(rt, query_string, "escape");
    const given_symbol = symbol.create_symbol(rt, text(rt, "given"));
    var outcome = test_runtime.outcome_of(rt, function.call(
        rt,
        escape_function,
        undefined_value,
        &.{given_symbol},
    ));
    try test_runtime.expect_thrown(rt, outcome, "TypeError");
    const trailing = string.string_from_utf16(rt, &.{ 'a', 0xD800 });
    outcome = test_runtime.outcome_of(rt, function.call(
        rt,
        escape_function,
        undefined_value,
        &.{trailing},
    ));
    switch (outcome) {
        .value => return error.TestExpectedThrow,
        .thrown => |thrown| {
            try expect_text(rt, try property(rt, thrown, "name"), "URIError");
            try expect_text(rt, try property(rt, thrown, "message"), "URI malformed");
            try expect_text(rt, try property(rt, thrown, "code"), "ERR_INVALID_URI");
            var descriptor: object.PropertyDescriptor = .{};
            const code_key = define.key_of(rt, "code");
            const found = try object.get_own_property(rt, thrown, code_key, &descriptor);
            try testing.expect(found);
            const field = object.descriptor_field;
            const wanted = field.writable | field.enumerable | field.configurable;
            try testing.expectEqual(wanted, descriptor.fields & wanted);
        },
    }
    const lone_low = string.string_from_utf16(rt, &.{0xDC00});
    outcome = test_runtime.outcome_of(rt, function.call(
        rt,
        escape_function,
        undefined_value,
        &.{lone_low},
    ));
    try test_runtime.expect_thrown(rt, outcome, "URIError");
}

test "unescapeBuffer decodes escapes, plus signs and invalid escapes" {
    //
    // Percent escapes become their byte and shorten the buffer to the bytes written,
    // a plus becomes a space only when decodeSpaces is truthy, a percent without two
    // hex digits stays with the units after it read again, and an input with no
    // percent to decode copies as Latin-1, wide units keeping their low byte.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const query_string = make_querystring(rt);
    const cases = [_]struct {
        input: []const u8,
        decode_spaces: Value,
        expected: []const u8,
    }{
        .{ .input = "abc", .decode_spaces = value_module.true_value, .expected = "abc" },
        .{ .input = "", .decode_spaces = value_module.true_value, .expected = "" },
        .{ .input = "a+b", .decode_spaces = value_module.true_value, .expected = "a b" },
        .{ .input = "a+b", .decode_spaces = value_module.false_value, .expected = "a+b" },
        .{ .input = "a+b", .decode_spaces = undefined_value, .expected = "a+b" },
        .{ .input = "a+b", .decode_spaces = number(1), .expected = "a b" },
        .{ .input = "a%20b", .decode_spaces = value_module.true_value, .expected = "a b" },
        .{ .input = "%41%42", .decode_spaces = value_module.false_value, .expected = "AB" },
        .{ .input = "%4a%4A", .decode_spaces = value_module.true_value, .expected = "JJ" },
        .{ .input = "%zz", .decode_spaces = value_module.true_value, .expected = "%zz" },
        .{ .input = "%2", .decode_spaces = value_module.true_value, .expected = "%2" },
        .{ .input = "%2z", .decode_spaces = value_module.true_value, .expected = "%2z" },
        .{ .input = "a%2Gb", .decode_spaces = value_module.true_value, .expected = "a%2Gb" },
        .{ .input = "%", .decode_spaces = value_module.true_value, .expected = "%" },
        .{ .input = "%%41", .decode_spaces = value_module.true_value, .expected = "%A" },
        .{ .input = "%+41", .decode_spaces = value_module.true_value, .expected = "% 41" },
        .{ .input = "a+b%41", .decode_spaces = value_module.true_value, .expected = "a bA" },
        .{ .input = "%ff%fe", .decode_spaces = value_module.true_value, .expected = "\xff\xfe" },
    };
    for (cases) |case| {
        const made = try call_named(
            rt,
            query_string,
            "unescapeBuffer",
            &.{ text(rt, case.input), case.decode_spaces },
        );
        try expect_bytes(rt, made, case.expected);
    }
    const wide = string.string_from_utf16(rt, &.{ 0x100, 0xE9, 0xD83D, 0xDE00 });
    const copied = try call_named(rt, query_string, "unescapeBuffer", &.{ wide, undefined_value });
    try expect_bytes(rt, copied, &.{ 0, 0xE9, 0x3D, 0 });
    const wide_escape = string.string_from_utf16(rt, &.{ '%', '4', 0x100 });
    const decoded = try call_named(
        rt,
        query_string,
        "unescapeBuffer",
        &.{ wide_escape, value_module.true_value },
    );
    try expect_bytes(rt, decoded, &.{ '%', '4', 0 });
}

test "unescapeBuffer reads indexOf, length and charCodeAt of a non-string input" {
    //
    // The indexOf calls come first, so null and a number throw, an empty array
    // copies through Buffer.from, an array holding a percent throws at charCodeAt,
    // and a String object and an object with indexOf, length and charCodeAt of its
    // own decode through the loop.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const query_string = make_querystring(rt);
    const target = try property(rt, query_string, "unescapeBuffer");
    var outcome = test_runtime.outcome_of(rt, function.call(
        rt,
        target,
        undefined_value,
        &.{value_module.null_value},
    ));
    try test_runtime.expect_thrown(rt, outcome, "TypeError");
    const number_call = function.call(rt, target, undefined_value, &.{number(123)});
    outcome = test_runtime.outcome_of(rt, number_call);
    try test_runtime.expect_thrown(rt, outcome, "TypeError");
    const empty = make_array_of(rt, &.{});
    try expect_bytes(rt, try call_function(rt, target, &.{empty}), &.{});
    const percent_array = make_array_of(rt, &.{ text(rt, "%"), text(rt, "4"), text(rt, "1") });
    outcome = test_runtime.outcome_of(rt, function.call(
        rt,
        target,
        undefined_value,
        &.{percent_array},
    ));
    try test_runtime.expect_thrown(rt, outcome, "TypeError");
    const string_global = try node_shared.read_global(rt, "String");
    const wrapped = try function.construct(rt, string_global, &.{text(rt, "%41+b")}, string_global);
    const decoded = try call_function(rt, target, &.{ wrapped, value_module.true_value });
    try expect_bytes(rt, decoded, "A b");
    const recorded = make_recorded(rt);
    const custom = object.create_plain_object(rt);
    const attributes = property_table.attribute.default_data;
    const index_of = custom_function(rt, index_of_body, "indexOf", 1, recorded);
    node_shared.define_data(rt, custom, "indexOf", index_of, attributes);
    const char_code_at = custom_function(rt, char_code_at_body, "charCodeAt", 1, recorded);
    node_shared.define_data(rt, custom, "charCodeAt", char_code_at, attributes);
    node_shared.define_data(rt, custom, "length", number(3), attributes);
    try expect_bytes(rt, try call_function(rt, target, &.{custom}), "A");
}

test "unescape decodes through decodeURIComponent and falls back to unescapeBuffer" {
    //
    // A valid escape decodes as UTF-8 and a plus stays a plus; an invalid escape
    // falls back to the QueryString object's unescapeBuffer, read at call time, with
    // decodeSpaces passed on, and toString called on what it gives. Replacing the
    // global decodeURIComponent changes the first attempt, and its throwing falls
    // back too.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const query_string = make_querystring(rt);
    try expect_text(rt, try call_named(rt, query_string, "unescape", &.{text(rt, "%41")}), "A");
    try expect_text(rt, try call_named(rt, query_string, "unescape", &.{text(rt, "a+b")}), "a+b");
    const euro = try call_named(rt, query_string, "unescape", &.{text(rt, "%E2%82%AC")});
    try expect_units(rt, euro, &.{0x20AC});
    try expect_text(rt, try call_named(rt, query_string, "unescape", &.{number(123)}), "123");
    try expect_text(
        rt,
        try call_named(rt, query_string, "unescape", &.{value_module.null_value}),
        "null",
    );
    const invalid = text(rt, "%zz+");
    const spaced = try call_named(
        rt,
        query_string,
        "unescape",
        &.{ invalid, value_module.true_value },
    );
    try expect_text(rt, spaced, "%zz ");
    const unspaced = try call_named(
        rt,
        query_string,
        "unescape",
        &.{ invalid, value_module.false_value },
    );
    try expect_text(rt, unspaced, "%zz+");
    const replaced = try call_named(rt, query_string, "unescape", &.{text(rt, "%FF")});
    try expect_units(rt, replaced, &.{0xFFFD});
    const recorded = make_recorded(rt);
    const custom_buffer = custom_function(rt, buffer_text_body, "unescapeBuffer", 2, recorded);
    try node_shared.set_property(rt, query_string, "unescapeBuffer", custom_buffer);
    const fallen = try call_named(
        rt,
        query_string,
        "unescape",
        &.{ invalid, value_module.true_value },
    );
    try expect_text(rt, fallen, "from-custom-buffer");
    try testing.expectEqual(@as(f64, 1), try recorded_count(rt, recorded));
    const last = try node_shared.state_get(rt, recorded, "last");
    try expect_text(rt, last, "%zz+");
    const last_second = try node_shared.state_get(rt, recorded, "lastSecond");
    try testing.expectEqual(value_module.true_value, last_second);
    const global = runtime_state.intrinsic(rt, .global_object);
    const bracket = custom_function(rt, bracket_body, "decodeURIComponent", 1, recorded);
    const attributes = property_table.attribute.writable | property_table.attribute.configurable;
    node_shared.define_data(rt, global, "decodeURIComponent", bracket, attributes);
    try expect_text(rt, try call_named(rt, query_string, "unescape", &.{text(rt, "%41")}), "[%41]");
    const throwing = custom_function(rt, throwing_body, "decodeURIComponent", 1, recorded);
    node_shared.define_data(rt, global, "decodeURIComponent", throwing, attributes);
    const after_throw = try call_named(rt, query_string, "unescape", &.{text(rt, "%41")});
    try expect_text(rt, after_throw, "from-custom-buffer");
}

test "stringify writes values by type, arrays once per element" {
    //
    // Strings escape, finite numbers write as text with the plus of scientific
    // notation escaped from 1e21, a BigInt and a boolean write as text, and null,
    // undefined, a symbol, a non-finite number and an object value write empty. An
    // empty array value leaves its key out, holes write empty, and keys write in
    // Object.keys order through their getters.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const query_string = make_querystring(rt);
    const given_symbol = symbol.create_symbol(rt, text(rt, "given"));
    const target = make_object(rt, &.{
        .{ .name = "a", .value = text(rt, "b c") },
        .{ .name = "d", .value = make_array_of(rt, &.{ text(rt, "e"), text(rt, "f") }) },
        .{ .name = "g", .value = text(rt, "") },
        .{ .name = "h", .value = number(0) },
        .{ .name = "i", .value = value_module.false_value },
        .{ .name = "j", .value = value_module.null_value },
        .{ .name = "k", .value = undefined_value },
        .{ .name = "l", .value = number(std.math.nan(f64)) },
        .{ .name = "m", .value = number(std.math.inf(f64)) },
        .{ .name = "o", .value = number(1e21) },
        .{ .name = "p", .value = number(-1e21) },
        .{ .name = "q", .value = number(1e20) },
        .{ .name = "r", .value = bigint.from_integer(rt, 123) },
        .{ .name = "s", .value = given_symbol },
        .{ .name = "t", .value = object.create_plain_object(rt) },
        .{ .name = "u", .value = make_array_of(rt, &.{}) },
        .{
            .name = "v",
            .value = make_array_of(rt, &.{ value_module.null_value, number(1), text(rt, "x") }),
        },
    });
    const made = try call_named(rt, query_string, "stringify", &.{target});
    const expected = "a=b%20c&d=e&d=f&g=&h=0&i=false&j=&k=&l=&m=&o=1e%2B21&p=-1e%2B21" ++
        "&q=100000000000000000000&r=123&s=&t=&v=&v=1&v=x";
    try expect_text(rt, made, expected);
    const holed = make_array_of(rt, &.{ undefined_value, text(rt, "x") });
    const holed_object = make_object(rt, &.{.{ .name = "a", .value = holed }});
    try expect_text(rt, try call_named(rt, query_string, "stringify", &.{holed_object}), "a=&a=x");
    const nested = make_array_of(rt, &.{make_array_of(rt, &.{text(rt, "x")})});
    const nested_object = make_object(rt, &.{.{ .name = "a", .value = nested }});
    try expect_text(rt, try call_named(rt, query_string, "stringify", &.{nested_object}), "a=");
    const ordered = make_object(rt, &.{
        .{ .name = "b", .value = number(1) },
        .{ .name = "2", .value = number(2) },
        .{ .name = "1", .value = number(3) },
    });
    try expect_text(rt, try call_named(rt, query_string, "stringify", &.{ordered}), "1=3&2=2&b=1");
    const recorded = make_recorded(rt);
    const with_getter = object.create_plain_object(rt);
    const getter = custom_function(rt, to_string_body, "get a", 0, recorded);
    const getter_attributes = property_table.attribute.enumerable |
        property_table.attribute.configurable;
    object.define_accessor_with_attributes(
        rt,
        with_getter,
        define.key_of(rt, "a"),
        getter,
        undefined_value,
        getter_attributes,
    );
    try expect_text(rt, try call_named(rt, query_string, "stringify", &.{with_getter}), "a=a%20b");
    const array_target = make_array_of(rt, &.{ text(rt, "a"), text(rt, "b") });
    try expect_text(rt, try call_named(rt, query_string, "stringify", &.{array_target}), "0=a&1=b");
    const non_objects = [_]Value{
        value_module.null_value,
        undefined_value,
        text(rt, "a=b"),
        number(123),
        value_module.true_value,
        try property(rt, query_string, "escape"),
    };
    for (non_objects) |value| {
        try expect_text(rt, try call_named(rt, query_string, "stringify", &.{value}), "");
    }
}

test "stringify reads sep, eq, options and QueryString.escape at call time" {
    //
    // A falsy sep and eq become & and =, other types add as they convert, a custom
    // encode function receives the primitive text of keys and values empty text
    // included, a non-function encodeURIComponent is ignored, and replacing
    // QueryString.escape changes the conversion while handing the original qsEscape
    // as options.encodeURIComponent keeps the original conversion, empty values and
    // the 1e21 escape included.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const query_string = make_querystring(rt);
    const target = make_object(rt, &.{
        .{ .name = "a", .value = text(rt, "b") },
        .{ .name = "c", .value = text(rt, "d") },
    });
    const falsy = [_]Value{
        text(rt, ""),
        value_module.null_value,
        number(0),
        value_module.false_value,
    };
    for (falsy) |given| {
        const made = try call_named(rt, query_string, "stringify", &.{ target, given, given });
        try expect_text(rt, made, "a=b&c=d");
    }
    const typed = try call_named(
        rt,
        query_string,
        "stringify",
        &.{ target, number(123), object.create_plain_object(rt) },
    );
    try expect_text(rt, typed, "a[object Object]b123c[object Object]d");
    const recorded = make_recorded(rt);
    const bracket = custom_function(rt, bracket_body, "encodeURIComponent", 1, recorded);
    const options = make_object(rt, &.{.{ .name = "encodeURIComponent", .value = bracket }});
    const custom_target = make_object(rt, &.{
        .{ .name = "", .value = text(rt, "") },
        .{ .name = "n", .value = number(1e21) },
        .{ .name = "z", .value = value_module.null_value },
    });
    const custom_made = try call_named(
        rt,
        query_string,
        "stringify",
        &.{ custom_target, undefined_value, undefined_value, options },
    );
    try expect_text(rt, custom_made, "[]=[]&[n]=[1e+21]&[z]=[]");
    const ignored = make_object(rt, &.{.{ .name = "encodeURIComponent", .value = text(rt, "x") }});
    const ignored_made = try call_named(
        rt,
        query_string,
        "stringify",
        &.{ target, undefined_value, undefined_value, ignored },
    );
    try expect_text(rt, ignored_made, "a=b&c=d");
    const primitive_options = try call_named(
        rt,
        query_string,
        "stringify",
        &.{ target, undefined_value, undefined_value, text(rt, "options") },
    );
    try expect_text(rt, primitive_options, "a=b&c=d");
    const number_encode = custom_function(rt, number_body, "encodeURIComponent", 1, recorded);
    const number_options = make_object(
        rt,
        &.{.{ .name = "encodeURIComponent", .value = number_encode }},
    );
    const single = make_object(rt, &.{.{ .name = "a", .value = text(rt, "b") }});
    const number_made = try call_named(
        rt,
        query_string,
        "stringify",
        &.{ single, undefined_value, undefined_value, number_options },
    );
    try expect_text(rt, number_made, "123=123");
    const number_equals = try call_named(
        rt,
        query_string,
        "stringify",
        &.{ single, undefined_value, number(2), number_options },
    );
    try expect_text(rt, number_equals, "125123");
    const original_escape = try property(rt, query_string, "escape");
    try node_shared.set_property(rt, query_string, "escape", bracket);
    const mutated = try call_named(rt, query_string, "stringify", &.{custom_target});
    try expect_text(rt, mutated, "[]=[]&[n]=[1e+21]&[z]=[]");
    const original_options = make_object(
        rt,
        &.{.{ .name = "encodeURIComponent", .value = original_escape }},
    );
    const original_made = try call_named(
        rt,
        query_string,
        "stringify",
        &.{ custom_target, undefined_value, undefined_value, original_options },
    );
    try expect_text(rt, original_made, "=&n=1e%2B21&z=");
    const changing = make_recorded(rt);
    const prefix = custom_function(rt, prefix_body, "encodeURIComponent", 1, recorded);
    node_shared.state_set(rt, changing, "first", bracket);
    node_shared.state_set(rt, changing, "second", prefix);
    const getter_options = object.create_plain_object(rt);
    const getter = custom_function(rt, changing_getter_body, "get encodeURIComponent", 0, changing);
    const getter_attributes = property_table.attribute.enumerable |
        property_table.attribute.configurable;
    object.define_accessor_with_attributes(
        rt,
        getter_options,
        define.key_of(rt, "encodeURIComponent"),
        getter,
        undefined_value,
        getter_attributes,
    );
    const getter_made = try call_named(
        rt,
        query_string,
        "stringify",
        &.{ single, undefined_value, undefined_value, getter_options },
    );
    try expect_text(rt, getter_made, "custom:a=custom:b");
    try testing.expectEqual(@as(f64, 2), try recorded_count(rt, changing));
    const object_global = try node_shared.read_global(rt, "Object");
    const keys = custom_function(rt, keys_body, "keys", 1, recorded);
    const attributes = property_table.attribute.writable | property_table.attribute.configurable;
    node_shared.define_data(rt, object_global, "keys", keys, attributes);
    const keys_target = make_object(rt, &.{
        .{ .name = "a", .value = number(1) },
        .{ .name = "z", .value = number(2) },
    });
    const keys_made = try call_named(
        rt,
        query_string,
        "stringify",
        &.{ keys_target, undefined_value, undefined_value, original_options },
    );
    try expect_text(rt, keys_made, "z=2");
}

test "parse splits pairs, gathers repeats and decodes marked keys and values" {
    //
    // The default scan splits on & and the first =, a plus becomes a space, a
    // repeated key gathers into an array, empty pairs add no key, a trailing
    // separator adds no pair, and only a key or value holding a percent and two hex
    // digits is decoded, through qsUnescape and its fallback. The result has no
    // prototype, so __proto__ is an ordinary key.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const query_string = make_querystring(rt);
    const input = text(rt, "a=b&c=d&a=e&f&g=&=h&&i=j&=");
    const made = try call_named(rt, query_string, "parse", &.{input});
    try testing.expectEqual(
        value_module.null_value,
        try object.get_prototype_of(rt, made),
    );
    try expect_keys(rt, made, &.{ "a", "c", "f", "g", "", "i" });
    const repeated = try property(rt, made, "a");
    try testing.expect(object.is_array(repeated));
    try expect_text(rt, try object.get_property(rt, repeated, object.index_key(0)), "b");
    try expect_text(rt, try object.get_property(rt, repeated, object.index_key(1)), "e");
    try expect_entry(rt, made, "c", "d");
    try expect_entry(rt, made, "f", "");
    try expect_entry(rt, made, "g", "");
    const empty_key = try property(rt, made, "");
    try testing.expect(object.is_array(empty_key));
    try expect_text(rt, try object.get_property(rt, empty_key, object.index_key(0)), "h");
    try expect_text(rt, try object.get_property(rt, empty_key, object.index_key(1)), "");
    const triple = try call_named(rt, query_string, "parse", &.{text(rt, "a=1&a=2&a=3")});
    const gathered = try property(rt, triple, "a");
    const gathered_length = try property(rt, gathered, "length");
    try testing.expectEqual(@as(f64, 3), try conversions.to_number(rt, gathered_length));
    try expect_text(rt, try object.get_property(rt, gathered, object.index_key(2)), "3");
    const encoded = try call_named(
        rt,
        query_string,
        "parse",
        &.{text(rt, "a+b=c+d&a%20b=%41+%zz+%2")},
    );
    const spaced = try property(rt, encoded, "a b");
    try expect_text(rt, try object.get_property(rt, spaced, object.index_key(0)), "c d");
    try expect_text(rt, try object.get_property(rt, spaced, object.index_key(1)), "A %zz %2");
    const marked = try call_named(
        rt,
        query_string,
        "parse",
        &.{text(rt, "%41=%42&%4=%41&%zz=%41&a=%+41&b=%41%zz")},
    );
    try expect_keys(rt, marked, &.{ "A", "%4", "%zz", "a", "b" });
    try expect_entry(rt, marked, "A", "B");
    try expect_entry(rt, marked, "%4", "A");
    try expect_entry(rt, marked, "a", "% 41");
    try expect_entry(rt, marked, "b", "A%zz");
    const proto_input = text(rt, "__proto__=x&constructor=y");
    const proto = try call_named(rt, query_string, "parse", &.{proto_input});
    try testing.expectEqual(value_module.null_value, try object.get_prototype_of(rt, proto));
    try expect_keys(rt, proto, &.{ "__proto__", "constructor" });
    try expect_entry(rt, proto, "__proto__", "x");
    const empties = [_][]const u8{ "", "&", "&&", "a=b&" };
    for (empties) |empty_input| {
        const parsed = try call_named(rt, query_string, "parse", &.{text(rt, empty_input)});
        if (std.mem.eql(u8, empty_input, "a=b&")) {
            try expect_keys(rt, parsed, &.{"a"});
        } else {
            try expect_keys(rt, parsed, &.{});
        }
    }
    const equals_only = try call_named(rt, query_string, "parse", &.{text(rt, "=")});
    try expect_entry(rt, equals_only, "", "");
    const in_value = try call_named(rt, query_string, "parse", &.{text(rt, "a=b=c&d==e")});
    try expect_entry(rt, in_value, "a", "b=c");
    try expect_entry(rt, in_value, "d", "=e");
    const non_strings = [_]Value{
        undefined_value,
        value_module.null_value,
        number(123),
        object.create_plain_object(rt),
    };
    for (non_strings) |value| {
        const parsed = try call_named(rt, query_string, "parse", &.{value});
        try expect_keys(rt, parsed, &.{});
        try testing.expectEqual(value_module.null_value, try object.get_prototype_of(rt, parsed));
    }
    const empty_options = object.create_plain_object(rt);
    const with_options = try call_named(
        rt,
        query_string,
        "parse",
        &.{ text(rt, "a=%41"), undefined_value, undefined_value, empty_options },
    );
    try expect_entry(rt, with_options, "a", "A");
}

test "parse counts pairs toward maxKeys, empty pairs included" {
    //
    // The default scan stops after 1000 pairs. In the general scan maxKeys of 2
    // stops after two pairs with empty pairs counting, zero, negative, NaN and a
    // non-number mean no limit, a fractional count steps over zero and so never
    // stops, and Infinity never reaches zero.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const query_string = make_querystring(rt);
    var built: std.ArrayList(u8) = .empty;
    defer built.deinit(testing.allocator);

    for (0..1005) |index| {
        if (index > 0) {
            try built.append(testing.allocator, '&');
        }
        try built.print(testing.allocator, "k{d}=v{d}", .{ index, index });
    }
    const many = try call_named(rt, query_string, "parse", &.{text(rt, built.items)});
    const object_global = try node_shared.read_global(rt, "Object");
    const keys = try node_shared.call_method(rt, object_global, "keys", &.{many});
    const key_count = try property(rt, keys, "length");
    try testing.expectEqual(@as(f64, 1000), try conversions.to_number(rt, key_count));
    try expect_entry(rt, many, "k999", "v999");
    try testing.expectEqual(undefined_value, try property(rt, many, "k1000"));
    const cases = [_]struct {
        input: []const u8,
        max_keys: Value,
        expected: []const []const u8,
    }{
        .{ .input = "a=1&b=2&c=3", .max_keys = number(2), .expected = &.{ "a", "b" } },
        .{ .input = "&&a=1", .max_keys = number(2), .expected = &.{} },
        .{ .input = "a=1&&b=2", .max_keys = number(2), .expected = &.{"a"} },
        .{ .input = "a=1&b=2", .max_keys = number(0), .expected = &.{ "a", "b" } },
        .{ .input = "a=1&b=2", .max_keys = number(-1), .expected = &.{ "a", "b" } },
        .{ .input = "a=1&b=2&c=3", .max_keys = number(1.5), .expected = &.{ "a", "b", "c" } },
        .{ .input = "a=1&b=2", .max_keys = number(std.math.nan(f64)), .expected = &.{ "a", "b" } },
        .{ .input = "a=1&b=2", .max_keys = number(std.math.inf(f64)), .expected = &.{ "a", "b" } },
        .{ .input = "a=1&b=2", .max_keys = text(rt, "1"), .expected = &.{ "a", "b" } },
    };
    for (cases) |case| {
        const options = make_object(rt, &.{.{ .name = "maxKeys", .value = case.max_keys }});
        const parsed = try call_named(
            rt,
            query_string,
            "parse",
            &.{ text(rt, case.input), undefined_value, undefined_value, options },
        );
        try expect_keys(rt, parsed, case.expected);
    }
    const changing = make_recorded(rt);
    node_shared.state_set(rt, changing, "first", number(2));
    node_shared.state_set(rt, changing, "second", number(1));
    const getter_options = object.create_plain_object(rt);
    const getter = custom_function(rt, changing_getter_body, "get maxKeys", 0, changing);
    const getter_attributes = property_table.attribute.enumerable |
        property_table.attribute.configurable;
    object.define_accessor_with_attributes(
        rt,
        getter_options,
        define.key_of(rt, "maxKeys"),
        getter,
        undefined_value,
        getter_attributes,
    );
    const getter_parsed = try call_named(
        rt,
        query_string,
        "parse",
        &.{ text(rt, "a=1&b=2&c=3"), undefined_value, undefined_value, getter_options },
    );
    try expect_keys(rt, getter_parsed, &.{"a"});
    try testing.expectEqual(@as(f64, 4), try recorded_count(rt, changing));
}

test "parse matches custom separators and equals signs unit by unit" {
    //
    // A multi-unit separator and equals sign split pairs, a partial match consumes
    // its units, a failed match restarts from the next unit, falsy and non-string
    // separators convert as the JavaScript converted them, and a separator or
    // equals sign converting to the empty string matches no unit, leaving the
    // leftover handling the JavaScript left.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const query_string = make_querystring(rt);
    const multi = try call_named(
        rt,
        query_string,
        "parse",
        &.{ text(rt, "a:=b;;c:=d"), text(rt, ";;"), text(rt, ":=") },
    );
    try expect_entry(rt, multi, "a", "b");
    try expect_entry(rt, multi, "c", "d");
    const partial_equals = try call_named(
        rt,
        query_string,
        "parse",
        &.{ text(rt, "a==b&c=d"), text(rt, "&"), text(rt, "==") },
    );
    try expect_entry(rt, partial_equals, "a", "b");
    try expect_entry(rt, partial_equals, "c=d", "");
    const partial_separator = try call_named(
        rt,
        query_string,
        "parse",
        &.{ text(rt, "x=1aaaby=2"), text(rt, "aab"), text(rt, "=") },
    );
    try expect_keys(rt, partial_separator, &.{"x"});
    try expect_entry(rt, partial_separator, "x", "1aaaby=2");
    const falsy = [_]Value{ text(rt, ""), value_module.null_value, number(0) };
    for (falsy) |given| {
        const parsed = try call_named(
            rt,
            query_string,
            "parse",
            &.{ text(rt, "a=b&c=d"), given, given },
        );
        try expect_entry(rt, parsed, "a", "b");
        try expect_entry(rt, parsed, "c", "d");
    }
    const typed = try call_named(
        rt,
        query_string,
        "parse",
        &.{ text(rt, "a1b2c1d"), number(2), number(1) },
    );
    try expect_entry(rt, typed, "a", "b");
    try expect_entry(rt, typed, "c", "d");
    const recorded = make_recorded(rt);
    const empty_converting = object.create_plain_object(rt);
    const to_string = custom_function(rt, empty_to_string_body, "toString", 0, recorded);
    const attributes = property_table.attribute.default_data;
    node_shared.define_data(rt, empty_converting, "toString", to_string, attributes);
    const no_separator = try call_named(
        rt,
        query_string,
        "parse",
        &.{ text(rt, "a=b&c=d"), empty_converting, text(rt, "=") },
    );
    try expect_keys(rt, no_separator, &.{"a"});
    try expect_entry(rt, no_separator, "a", "");
    const no_equals = try call_named(
        rt,
        query_string,
        "parse",
        &.{ text(rt, "a=b&c=d"), text(rt, "&"), empty_converting },
    );
    const gathered = try property(rt, no_equals, "");
    try testing.expect(object.is_array(gathered));
    try expect_text(rt, try object.get_property(rt, gathered, object.index_key(0)), "a=b");
    try expect_text(rt, try object.get_property(rt, gathered, object.index_key(1)), "c=d");
    const semicolon = try call_named(rt, query_string, "parse", &.{text(rt, "a=b;c=d")});
    try expect_entry(rt, semicolon, "a", "b;c=d");
}

test "parse decodes through a custom decoder and QueryString.unescape at call time" {
    //
    // A custom decoder receives every key and value with a plus as %20, its throwing
    // falls back to the QueryString object's unescape with decodeSpaces true, a
    // non-function decodeURIComponent is ignored, and replacing QueryString.unescape
    // makes parse decode through the replacement as a custom decoder. A decoder
    // giving null for a value makes a repeated key throw reading pop of null, as
    // addKeyVal read it.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const query_string = make_querystring(rt);
    const recorded = make_recorded(rt);
    const bracket = custom_function(rt, bracket_body, "decodeURIComponent", 1, recorded);
    const options = make_object(rt, &.{.{ .name = "decodeURIComponent", .value = bracket }});
    const custom = try call_named(
        rt,
        query_string,
        "parse",
        &.{ text(rt, "a+b=c+d&e=%41"), undefined_value, undefined_value, options },
    );
    try expect_entry(rt, custom, "[a%20b]", "[c%20d]");
    try expect_entry(rt, custom, "[e]", "[%41]");
    const throwing = custom_function(rt, throwing_body, "decodeURIComponent", 1, recorded);
    const throwing_options = make_object(
        rt,
        &.{.{ .name = "decodeURIComponent", .value = throwing }},
    );
    const fallen = try call_named(
        rt,
        query_string,
        "parse",
        &.{ text(rt, "a=%41&b=c+d"), undefined_value, undefined_value, throwing_options },
    );
    try expect_entry(rt, fallen, "a", "A");
    try expect_entry(rt, fallen, "b", "c d");
    const ignored = make_object(rt, &.{.{ .name = "decodeURIComponent", .value = text(rt, "x") }});
    const ignored_parsed = try call_named(
        rt,
        query_string,
        "parse",
        &.{ text(rt, "a=%41"), undefined_value, undefined_value, ignored },
    );
    try expect_entry(rt, ignored_parsed, "a", "A");
    const prefix = custom_function(rt, prefix_body, "unescape", 2, recorded);
    try node_shared.set_property(rt, query_string, "unescape", prefix);
    const mutated = try call_named(rt, query_string, "parse", &.{text(rt, "a=b+c")});
    try expect_entry(rt, mutated, "custom:a", "custom:b%20c");
    const fallen_mutated = try call_named(
        rt,
        query_string,
        "parse",
        &.{ text(rt, "a=b"), undefined_value, undefined_value, throwing_options },
    );
    try expect_entry(rt, fallen_mutated, "custom:a", "custom:b");
    const null_decoder = custom_function(rt, null_value_body, "decodeURIComponent", 1, recorded);
    const null_options = make_object(
        rt,
        &.{.{ .name = "decodeURIComponent", .value = null_decoder }},
    );
    const parse = try property(rt, query_string, "parse");
    const outcome = test_runtime.outcome_of(rt, function.call(
        rt,
        parse,
        undefined_value,
        &.{ text(rt, "a=1&a=2"), undefined_value, undefined_value, null_options },
    ));
    try test_runtime.expect_thrown(rt, outcome, "TypeError");
}

test "the tables, char codes and pairs count give node's values" {
    //
    // The noEscape, isHex and unhex tables answer for boundary units, charCodes
    // gives each unit of a separator, stringifyPrimitive converts by type, and the
    // pairs decrement steps over zero for a fractional count and reports zero only
    // on reaching it exactly.
    //
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    try testing.expect(node_querystring.no_escape_unit('a'));
    try testing.expect(node_querystring.no_escape_unit('~'));
    try testing.expect(node_querystring.no_escape_unit('!'));
    try testing.expect(!node_querystring.no_escape_unit(' '));
    try testing.expect(!node_querystring.no_escape_unit('/'));
    try testing.expect(!node_querystring.no_escape_unit(0));
    try testing.expect(node_querystring.is_hex_unit('9'));
    try testing.expect(node_querystring.is_hex_unit('F'));
    try testing.expect(node_querystring.is_hex_unit('f'));
    try testing.expect(!node_querystring.is_hex_unit('g'));
    try testing.expect(!node_querystring.is_hex_unit(0x100));
    try testing.expectEqual(@as(?u8, 0), node_querystring.unhex_unit('0'));
    try testing.expectEqual(@as(?u8, 15), node_querystring.unhex_unit('f'));
    try testing.expectEqual(@as(?u8, null), node_querystring.unhex_unit('g'));
    try testing.expectEqual(@as(?u8, null), node_querystring.unhex_unit(0x20AC));
    const code_text = string.string_from_utf16(rt, &.{ 'a', 0xE9 });
    const codes = try node_querystring.char_codes(rt, code_text);
    defer runtime_state.system_allocator(rt).free(codes);

    try testing.expectEqual(@as(usize, 2), codes.len);
    try testing.expectEqual(number('a'), codes[0]);
    try testing.expectEqual(number(0xE9), codes[1]);
    const empty_codes = try node_querystring.char_codes(rt, text(rt, ""));
    defer runtime_state.system_allocator(rt).free(empty_codes);

    try testing.expectEqual(@as(usize, 0), empty_codes.len);
    try expect_text(rt, try node_querystring.stringify_primitive(rt, text(rt, "x")), "x");
    try expect_text(rt, try node_querystring.stringify_primitive(rt, number(1.5)), "1.5");
    try expect_text(
        rt,
        try node_querystring.stringify_primitive(rt, number(std.math.inf(f64))),
        "",
    );
    const true_primitive = try node_querystring.stringify_primitive(rt, value_module.true_value);
    try expect_text(rt, true_primitive, "true");
    try expect_text(rt, try node_querystring.stringify_primitive(rt, value_module.null_value), "");
    var pairs = number(2);
    try testing.expect(!try node_querystring.decrement_pairs(rt, &pairs));
    try testing.expectEqual(number(1), pairs);
    try testing.expect(try node_querystring.decrement_pairs(rt, &pairs));
    try testing.expectEqual(number(0), pairs);
    pairs = number(1.5);
    try testing.expect(!try node_querystring.decrement_pairs(rt, &pairs));
    try testing.expect(!try node_querystring.decrement_pairs(rt, &pairs));
    try testing.expectEqual(number(-0.5), pairs);
    const encoded = try node_querystring.encode_str(rt, text(rt, "a b"));
    try expect_text(rt, encoded, "a%20b");
    node_querystring.assign_index(rt, text(rt, "abc"), 3, text(rt, "x")) catch {
        const thrown = rt.pending_exception;
        rt.pending_exception = undefined_value;
        try expect_text(rt, try property(rt, thrown, "name"), "TypeError");
        return;
    };
    return error.TestExpectedThrow;
}
