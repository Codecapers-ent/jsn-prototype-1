//
// Tests errors.zig.
//

const std = @import("std");
const bigint = @import("bigint.zig");
const errors = @import("errors.zig");
const object = @import("object.zig");
const platform_module = @import("platform.zig");
const realm = @import("realm.zig");
const runtime_state = @import("runtime-state.zig");
const string = @import("string.zig");
const symbol = @import("symbol.zig");
const value_module = @import("value.zig");

const testing = std.testing;

const Runtime = runtime_state.Runtime;
const Value = value_module.Value;

const imports_none: [1]u64 = .{0};

//
// Makes a runtime on the host for one test.
//
pub fn create_test_runtime(platform: *platform_module.Platform) *Runtime {
    platform_module.init_platform(platform, .linux, &imports_none);
    return realm.create_runtime(platform, @frameAddress());
}

//
// Checks that the pending exception is an error whose "Name: message" text is `expected`.
//
fn expect_pending(rt: *Runtime, result: runtime_state.Thrown, expected: []const u8) !void {
    try testing.expectEqual(error.Thrown, result);
    const thrown = rt.pending_exception;
    try testing.expect(errors.is_error(thrown));
    const header = try errors.error_header_text(rt, thrown);
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(testing.allocator);
    try string.append_utf8(rt, &text, testing.allocator, header, false);
    try testing.expectEqualStrings(expected, text.items);
}

test "throw helpers build the node messages" {
    var platform: platform_module.Platform = undefined;
    const rt = create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    try expect_pending(rt, errors.throw_type_error(rt, "bad"), "TypeError: bad");
    try expect_pending(rt, errors.throw_range_error(rt, "far"), "RangeError: far");
    try expect_pending(rt, errors.throw_reference_error(rt, "gone"), "ReferenceError: gone");
    try expect_pending(rt, errors.throw_syntax_error(rt, "odd"), "SyntaxError: odd");
    try expect_pending(rt, errors.throw_error(rt, .uri_error, "uri"), "URIError: uri");
    const key = object.key_from_bytes(rt, "x");
    try expect_pending(rt, errors.throw_type_error_key(rt, "a ", key, " b"), "TypeError: a x b");
    try expect_pending(
        rt,
        errors.throw_property_of_nullish(rt, value_module.undefined_value, key, "read"),
        "TypeError: Cannot read properties of undefined (reading 'x')",
    );
    try expect_pending(
        rt,
        errors.throw_not_callable(rt, value_module.from_number(1), "function"),
        "TypeError: 1 is not a function",
    );
    try expect_pending(
        rt,
        errors.throw_read_only_assignment(rt, key, value_module.from_number(2)),
        "TypeError: Cannot assign to read only property 'x' of 2",
    );
    try expect_pending(
        rt,
        errors.throw_reference_error_name(rt, "", "y", " is not defined"),
        "ReferenceError: y is not defined",
    );
    try expect_pending(
        rt,
        errors.throw_invalid_argument_type(rt, "n", "string", value_module.null_value),
        "TypeError: The \"n\" argument must be of type string. Received null",
    );
    try expect_pending(
        rt,
        errors.throw_invalid_argument_type(rt, "n", "string", value_module.from_number(5)),
        "TypeError: The \"n\" argument must be of type string. Received type number (5)",
    );
    const long = string.string_from_latin1(rt, "abcdefghijklmnopqrstuvwxyz0123456789");
    try expect_pending(
        rt,
        errors.throw_invalid_argument_type(rt, "n", "number", long),
        "TypeError: The \"n\" argument must be of type number. Received type string " ++
            "('abcdefghijklmnopqrstuvwx...)",
    );
    const plain = object.create_object(rt, runtime_state.intrinsic(rt, .object_prototype));
    try expect_pending(
        rt,
        errors.throw_invalid_argument_type(rt, "n", "number", plain),
        "TypeError: The \"n\" argument must be of type number. Received an instance of Object",
    );
}

test "error_header_text leaves out an empty name or message" {
    var platform: platform_module.Platform = undefined;
    const rt = create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const without_message = errors.create_error(rt, .type_error, "");
    const header = try errors.error_header_text(rt, without_message);
    try testing.expect(string.equals_latin1(rt, header, "TypeError"));
    try testing.expect(!errors.is_error(value_module.from_number(0)));
}

test "type_name_of and prefix_of_characters" {
    try testing.expectEqualStrings("number", errors.type_name_of(value_module.from_number(1)));
    try testing.expectEqualStrings("boolean", errors.type_name_of(value_module.true_value));
    try testing.expectEqualStrings("ab", errors.prefix_of_characters("abc", 2));
    try testing.expectEqualStrings("\xc3\xa9b", errors.prefix_of_characters("\xc3\xa9bc", 2));
    try testing.expectEqualStrings("\xc3", errors.prefix_of_characters("\xc3", 2));
    try testing.expectEqualStrings("", errors.prefix_of_characters("", 3));
}

test "prototype_of_kind names a prototype for every kind" {
    inline for (std.meta.fields(errors.ErrorKind)) |field| {
        const kind: errors.ErrorKind = @enumFromInt(field.value);
        _ = errors.prototype_of_kind(kind);
    }
}

test "stack_text and set_stack_value" {
    var platform: platform_module.Platform = undefined;
    const rt = create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const thrown = errors.create_error(rt, .range_error, "far");
    const stack = try errors.stack_text(rt, thrown);
    try testing.expect(string.equals_latin1(rt, stack, "RangeError: far" ++ errors.stack_frame_line));
    const replacement = string.string_from_latin1(rt, "replaced");
    errors.set_stack_value(rt, thrown, replacement);
    const read = try object.get_named(rt, thrown, .stack);
    try testing.expect(string.equals_latin1(rt, read, "replaced"));
}

test "messages name symbols, objects and other primitive types" {
    var platform: platform_module.Platform = undefined;
    const rt = create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const sym = symbol.create_symbol(rt, string.string_from_latin1(rt, "s"));
    try expect_pending(rt, errors.throw_type_error_key(rt, "", sym, ""), "TypeError: Symbol(s)");
    const plain = object.create_object(rt, runtime_state.intrinsic(rt, .object_prototype));
    const key = object.key_from_bytes(rt, "x");
    try expect_pending(
        rt,
        errors.throw_read_only_assignment(rt, key, plain),
        "TypeError: Cannot assign to read only property 'x' of object '#<Object>'",
    );
    const bare = object.create_object(rt, value_module.null_value);
    try expect_pending(
        rt,
        errors.throw_invalid_argument_type(rt, "n", "number", bare),
        "TypeError: The \"n\" argument must be of type number. Received [Object: null prototype] {}",
    );
    try testing.expectEqualStrings("string", errors.type_name_of(string.string_from_latin1(rt, "")));
    try testing.expectEqualStrings("symbol", errors.type_name_of(sym));
}

test "error_header_text of an object with no name or message, and a function received" {
    var platform: platform_module.Platform = undefined;
    const rt = create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const bare = object.create_object(rt, value_module.null_value);
    const header = try errors.error_header_text(rt, bare);
    try testing.expect(string.equals_latin1(rt, header, "Error"));
    const constructor = runtime_state.intrinsic(rt, .object_constructor);
    try expect_pending(
        rt,
        errors.throw_invalid_argument_type(rt, "n", "number", constructor),
        "TypeError: The \"n\" argument must be of type number. Received function Object",
    );
    try testing.expectEqualStrings("bigint", errors.type_name_of(bigint.from_integer(rt, 1)));
}
