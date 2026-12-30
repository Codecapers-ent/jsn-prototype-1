//
// Tests for define.zig.
//

const std = @import("std");
const define = @import("define.zig");
const object = @import("../object.zig");
const runtime_state = @import("../runtime-state.zig");
const test_runtime = @import("../test-runtime.zig");
const value_module = @import("../value.zig");

const testing = std.testing;
const field = object.descriptor_field;

//
// Returns the descriptor of `target`'s own property `key`, failing the test when it has none.
//
fn own_descriptor(rt: *runtime_state.Runtime, target: value_module.Value, key: value_module.Value) !object.PropertyDescriptor {
    var descriptor: object.PropertyDescriptor = .{};
    try testing.expect(try object.get_own_property(rt, target, key, &descriptor));
    return descriptor;
}

//
// Makes the value symbol_value defines in the test below.
//
fn make_answer(rt: *runtime_state.Runtime) value_module.Value {
    _ = rt;
    return value_module.from_number(42);
}

test "member_value and symbol_value define a value the executable holds, with the attributes given" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const target = object.create_plain_object(rt);
    // Outside the runtime package every slot keeps its mark.
    try testing.expectEqualStrings("answer", define.value_name(define.value_member("answer", @src())).?);
    define.member_value(rt, target, "answer", value_module.from_number(42), 0, @src());
    const descriptor = try own_descriptor(rt, target, define.key_of(rt, "answer"));
    try testing.expectEqual(value_module.from_number(42), descriptor.value);
    try testing.expectEqual(@as(u64, 0), descriptor.fields & (field.writable | field.enumerable | field.configurable));
    define.symbol_value(rt, target, null, .unscopables, make_answer, @import("../property-table.zig").attribute.configurable, @src());
    const symbol_descriptor = try own_descriptor(rt, target, runtime_state.well_known_symbol_value(rt, .unscopables));
    try testing.expectEqual(value_module.from_number(42), symbol_descriptor.value);
    try testing.expect(symbol_descriptor.fields & field.configurable != 0);
    try testing.expect(symbol_descriptor.fields & field.enumerable == 0);
}

test "Object.prototype's and Array.prototype's methods that may be left out name their holder" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    // Installing the built-ins stops on a member that may be left out of one of these objects
    // without naming it as its holder; the members held are defined as any other.
    const object_prototype = runtime_state.intrinsic(rt, .object_prototype);
    const array_prototype = runtime_state.intrinsic(rt, .array_prototype);
    _ = try own_descriptor(rt, object_prototype, define.key_of(rt, "hasOwnProperty"));
    _ = try own_descriptor(rt, array_prototype, define.key_of(rt, "push"));
    _ = try own_descriptor(rt, array_prototype, runtime_state.well_known_symbol_value(rt, .unscopables));
}

//
// A body for the tests below to take the code of, which gives 1.
//
fn first_body(rt: *runtime_state.Runtime, call: *const define.NativeCall) runtime_state.Thrown!value_module.Value {
    _ = rt;
    _ = call;
    return value_module.from_number(1);
}

//
// A second body, which gives 2, so the tests can tell two bodies' code apart.
//
fn second_body(rt: *runtime_state.Runtime, call: *const define.NativeCall) runtime_state.Thrown!value_module.Value {
    _ = rt;
    _ = call;
    return value_module.from_number(2);
}

//
// Outside the runtime package nothing is left out, so a function kept by any of its names gets
// its body's code, the same code native_code gives it.
//
test "kept_code_of_names gives the body's code when the executable keeps it" {
    const code = define.kept_code_of_names(&.{ "first", "alias" }, first_body, @src());
    try std.testing.expect(code == define.native_code(first_body));
    try std.testing.expect(define.kept_code("second", second_body, @src()) == define.native_code(second_body));
}

//
// A bundle gives each body's code in the order the bodies are listed.
//
test "kept_codes_of_names gives each body's code in order" {
    const codes = define.kept_codes_of_names(&.{"Pair"}, .{ first_body, second_body }, @src());
    try std.testing.expectEqual(2, codes.len);
    try std.testing.expect(codes[0] == define.native_code(first_body));
    try std.testing.expect(codes[1] == define.native_code(second_body));
}

//
// The name that keeps every module function for a program that lists a module's values is one
// no program names by accident, as the linker's copy of it must be the same text.
//
test "listed_functions_name is the linker's name for listed functions" {
    try std.testing.expectEqualStrings("jsn-listed-functions", define.listed_functions_name);
    try std.testing.expect(std.mem.indexOfScalar(u8, define.listed_functions_name, ':') == null);
}
