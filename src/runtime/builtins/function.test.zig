//
// Tests for function.zig.
//

const std = @import("std");
const function = @import("function.zig");
const json_test = @import("json.test.zig");
const platform_module = @import("../platform.zig");
const realm = @import("../realm.zig");
const runtime_state = @import("../runtime-state.zig");
const string = @import("../string.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const Value = value_module.Value;

test "dynamic_function_text joins parameters and body as CreateDynamicFunction does" {
    var platform: platform_module.Platform = undefined;
    const rt = json_test.create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const gpa = runtime_state.system_allocator(rt);
    const arguments = [_]Value{
        string.string_from_latin1(rt, "a"),
        string.string_from_latin1(rt, "b"),
        string.string_from_latin1(rt, "return a + b"),
    };
    const text = try function.dynamic_function_text(rt, .normal, &arguments);
    defer gpa.free(text);
    try testing.expectEqualStrings("function anonymous(a,b\n) {\nreturn a + b\n}", text);
}

test "dynamic_function_text converts numbers and uses an empty body with no arguments" {
    var platform: platform_module.Platform = undefined;
    const rt = json_test.create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const gpa = runtime_state.system_allocator(rt);
    const empty = try function.dynamic_function_text(rt, .async_generator, &.{});
    defer gpa.free(empty);
    try testing.expectEqualStrings("async function* anonymous(\n) {\n\n}", empty);
    const arguments = [_]Value{value_module.from_number(42)};
    const body_only = try function.dynamic_function_text(rt, .generator, &arguments);
    defer gpa.free(body_only);
    try testing.expectEqualStrings("function* anonymous(\n) {\n42\n}", body_only);
}

test "the Function constructor makes an empty function with no arguments and throws for source" {
    var platform: platform_module.Platform = undefined;
    const rt = json_test.create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const empty = try json_test.call_body(rt, function.function_constructor, &.{});
    try testing.expect(value_module.is_object(empty));
    const arguments = [_]Value{string.string_from_latin1(rt, "return 1")};
    try testing.expectError(error.Thrown, json_test.call_body(rt, function.function_constructor, &arguments));
}
