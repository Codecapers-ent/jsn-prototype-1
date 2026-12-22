//
// Tests exports-elements.zig.
//

const std = @import("std");
const test_runtime = @import("test-runtime.zig");
const elements = @import("exports-elements.zig");
const object = @import("object.zig");
const platform_module = @import("platform.zig");
const promise = @import("promise.zig");
const realm = @import("realm.zig");
const runtime_state = @import("runtime-state.zig");
const value_module = @import("value.zig");

const testing = std.testing;

const Runtime = runtime_state.Runtime;


//
// Makes a runtime on the host for one test.
//
pub fn create_test_runtime(platform: *platform_module.Platform) *Runtime {
    test_runtime.init_host_platform(platform);
    return realm.create_runtime(platform, @frameAddress());
}

test "private fields are defined once, read and written" {
    var platform: platform_module.Platform = undefined;
    const rt = create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const name = elements.jsn_private_name_create(rt, @intFromPtr("#x"), 2);
    const target = object.create_plain_object(rt);
    const one = value_module.from_number(1);
    const two = value_module.from_number(2);
    try testing.expectEqual(value_module.false_value, elements.jsn_private_in(rt, name, target));
    try testing.expectEqual(value_module.exception_value, elements.jsn_private_get(rt, target, name));
    _ = promise.take_exception(rt);
    try testing.expectEqual(one, elements.jsn_private_define(rt, target, name, one));
    try testing.expectEqual(value_module.exception_value, elements.jsn_private_define(rt, target, name, one));
    _ = promise.take_exception(rt);
    try testing.expectEqual(two, elements.jsn_private_set(rt, target, name, two));
    try testing.expectEqual(two, elements.jsn_private_get(rt, target, name));
    try testing.expectEqual(value_module.true_value, elements.jsn_private_in(rt, name, target));
}

test "normalize folds dot segments" {
    var buffer: [64]u8 = undefined;
    try testing.expectEqualStrings("/a/c.mjs", elements.normalize(&buffer, "/a/b/../c.mjs").?);
    try testing.expectEqualStrings("a/c", elements.normalize(&buffer, "./a/./c").?);
    try testing.expectEqualStrings("../x", elements.normalize(&buffer, "../x").?);
}

test "normalize folds a leading parent and refuses a path that does not fit" {
    var buffer: [4]u8 = undefined;
    try testing.expectEqualStrings("b", elements.normalize(&buffer, "a/../b").?);
    try testing.expect(elements.normalize(&buffer, "abcdef") == null);
}

test "super property get and set use the home object's prototype" {
    var platform: platform_module.Platform = undefined;
    const rt = create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const base = object.create_plain_object(rt);
    const home = object.create_plain_object(rt);
    _ = try object.set_prototype_of(rt, home, base);
    const this = object.create_plain_object(rt);
    const key = object.key_from_bytes(rt, "p");
    const one = value_module.from_number(1);
    try testing.expectEqual(one, elements.jsn_set_super_property(rt, home, this, key, one));
    // The write lands on the receiver, so the base still has no `p`.
    try testing.expectEqual(one, try object.get(rt, this, key, this));
    try testing.expectEqual(value_module.undefined_value, elements.jsn_get_super_property(rt, home, this, key));
    _ = try object.set_prototype_of(rt, home, value_module.null_value);
    try testing.expectEqual(value_module.exception_value, elements.jsn_get_super_property(rt, home, this, key));
    _ = promise.take_exception(rt);
    // A frozen receiver refuses the write, which a strict super assignment throws.
    _ = try object.set_prototype_of(rt, home, base);
    _ = try object.set_integrity_level(rt, this, true);
    try testing.expectEqual(value_module.exception_value, elements.jsn_set_super_property(rt, home, this, key, one));
    _ = promise.take_exception(rt);
    // Non-strict code ignores the refused write, and a null super base still throws.
    const two = value_module.from_number(2);
    try testing.expectEqual(two, elements.jsn_set_super_property_non_strict(rt, home, this, key, two));
    try testing.expectEqual(one, try object.get(rt, this, key, this));
    _ = try object.set_prototype_of(rt, home, value_module.null_value);
    try testing.expectEqual(value_module.exception_value, elements.jsn_set_super_property_non_strict(rt, home, this, key, two));
    _ = promise.take_exception(rt);
}

test "template objects are made once with cooked, undefined and raw parts" {
    var platform: platform_module.Platform = undefined;
    const rt = create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    // Two parts: cooked "a" raw "a"; cooked undefined raw "\\u".
    const record = [_]u64{ 2, 1, 1, 'a' | ('a' << 8), std.math.maxInt(u64), 2, '\\' | ('u' << 8) };
    var cell: value_module.Value = 0;
    const strings = elements.jsn_template_object(rt, @intFromPtr(&cell), @intFromPtr(&record));
    try testing.expectEqual(strings, cell);
    try testing.expectEqual(strings, elements.jsn_template_object(rt, @intFromPtr(&cell), 0));
    try testing.expectEqual(value_module.undefined_value, try object.get(rt, strings, object.index_key(1), strings));
}

test "arguments objects hold the values and a length" {
    var platform: platform_module.Platform = undefined;
    const rt = create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const values = [_]value_module.Value{ value_module.from_number(4), value_module.from_number(5) };
    const arguments = elements.jsn_arguments_create(rt, 2, @intFromPtr(&values), value_module.undefined_value);
    try testing.expectEqual(values[1], try object.get(rt, arguments, object.index_key(1), arguments));
    const length = try object.get(rt, arguments, runtime_state.name_value(rt, .length), arguments);
    try testing.expectEqual(value_module.from_number(2), length);
}

//
// Checks a mapped arguments object, a non-strict function's: the values and the length, with
// `callee` the function itself, where an unmapped one's `callee` throws.
//
test "a mapped arguments object has the function as callee" {
    var platform: platform_module.Platform = undefined;
    const rt = create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    const values = [_]value_module.Value{ value_module.from_number(4), value_module.from_number(5) };
    const callee = object.create_object(rt, value_module.null_value);
    const arguments = elements.jsn_arguments_create_mapped(rt, 2, @intFromPtr(&values), callee, 0, 0);
    try testing.expectEqual(values[0], try object.get(rt, arguments, object.index_key(0), arguments));
    const length = try object.get(rt, arguments, runtime_state.name_value(rt, .length), arguments);
    try testing.expectEqual(value_module.from_number(2), length);
    try testing.expectEqual(callee, try object.get(rt, arguments, object.key_from_bytes(rt, "callee"), arguments));
    const strict = elements.jsn_arguments_create(rt, 2, @intFromPtr(&values), callee);
    try testing.expectError(error.Thrown, object.get(rt, strict, object.key_from_bytes(rt, "callee"), strict));
    _ = promise.take_exception(rt);
}

//
// Checks import.source() of a computed specifier: a specifier whose conversion to a string throws
// rejects with what it threw, a path finds the compiled-in module beside the importing module and
// rejects with that module's error, and a path or bare specifier that names no compiled-in module
// rejects with the TypeError import() gives.
//
test "import.source() of a computed specifier finds the module or rejects" {
    const module_records = @import("module-records.zig");
    const program_info = @import("program-info.zig");
    const define = @import("builtins/define.zig");
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const TwoModules = extern struct {
        program: program_info.ProgramInfo,
        modules: [2]program_info.ModuleInfo,
    };
    const main_path = "/work/main.js";
    const broken_path = "/work/lib/broken.js";
    const message = "lib/broken.js:1:1: bad";
    var modules: [2]program_info.ModuleInfo = undefined;
    for (&modules, [_][]const u8{ main_path, broken_path }) |*module, path| {
        module.* = .{
            .instantiate_info = 0,
            .body_info = 0,
            .flags = 0,
            .path_address = @intFromPtr(path.ptr),
            .path_length = path.len,
            .requested_modules_address = 0,
            .requested_module_count = 0,
            .environment_cell_address = 0,
            .exports_address = 0,
            .export_count = 0,
        };
    }
    modules[1].flags = program_info.module_flag_failed_syntax;
    modules[1].failure_message_address = @intFromPtr(message.ptr);
    modules[1].failure_message_length = message.len;
    var program: TwoModules = .{
        .program = .{
            .module_count = 2,
            .globals_address = 0,
            .globals_count = 0,
            .relocations_address = 0,
            .relocation_count = 0,
            .linked_image_base = 0,
        },
        .modules = modules,
    };
    rt.program = &program.program;
    module_records.init_module_records(rt);
    defer module_records.deinit_module_records(rt);

    const cases = [_]struct { []const u8, []const u8 }{
        .{ "./lib/broken.js", message },
        .{ "./lib/../lib/broken.js", message },
        .{ "./lib/nothere.js", "Cannot find module './lib/nothere.js'" },
        .{ "lodash", "Cannot find module 'lodash'" },
    };
    for (cases) |case| {
        const rejected = elements.jsn_dynamic_import_source_specifier(
            rt,
            0,
            test_runtime.text(rt, case[0]),
            value_module.undefined_value,
        );
        const state = promise.promise_of(rejected);
        state.is_handled = 1;
        promise.untrack_rejection(rt, rejected);
        const reason_message = test_runtime.outcome_of(
            rt,
            object.get_property(rt, state.result, define.key_of(rt, "message")),
        );
        try test_runtime.expect_text(rt, reason_message, case[1]);
    }
    const thrower = object.create_plain_object(rt);
    const to_string = test_runtime.lookup(rt, "Symbol.prototype.valueOf");
    try object.set_property(rt, thrower, define.key_of(rt, "toString"), to_string);
    const rejected = elements.jsn_dynamic_import_source_specifier(rt, 0, thrower, value_module.undefined_value);
    const state = promise.promise_of(rejected);
    state.is_handled = 1;
    promise.untrack_rejection(rt, rejected);
    const type_prototype = runtime_state.intrinsic(rt, .type_error_prototype);
    try testing.expectEqual(type_prototype, try object.get_prototype_of(rt, state.result));
}
