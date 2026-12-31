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
const string = @import("string.zig");
const value_module = @import("value.zig");

const testing = std.testing;

const Runtime = runtime_state.Runtime;
const Value = value_module.Value;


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
// rejects with what it threw, and a path finds the compiled-in module beside the importing module
// and rejects with that module's error. "computed specifiers that name no compiled-in module"
// checks the specifiers that name none.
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
        try testing.expect(promise.run_jobs(rt) == null);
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

//
// Calls the method `name` of `target` with `arguments`.
//
fn call_method(rt: *Runtime, target: Value, name: []const u8, arguments: []const Value) !Value {
    const function = @import("function.zig");
    const define = @import("builtins/define.zig");
    const method = try object.get_property(rt, target, define.key_of(rt, name));
    return function.call(rt, method, target, arguments);
}

//
// Checks computed specifiers that name no module compiled into the program, against a folder
// made on disk. find_unloadable finds a relative or absolute path that is there as a module jsn
// did not compile and one that is not as missing, and a bare name in the node_modules folder of
// the importer's folder or of any folder above it, by its package name, the first part of the name
// or the first two for a scoped one. import() and import.source() then reject as node's resolver
// does: a path or package that is not there with node's ERR_MODULE_NOT_FOUND from
// node:internal/errors, and a file that is there, which node would load, with jsn's EvalError,
// since loading it would need code compiled at run time.
//
test "computed specifiers that name no compiled-in module reject as node's resolver does" {
    const module_records = @import("module-records.zig");
    const program_info = @import("program-info.zig");
    const define = @import("builtins/define.zig");
    const native_modules_test = @import("builtins/node-modules.test.zig");
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var modules: native_modules_test.NativeModules = undefined;
    try modules.init(rt);
    defer modules.deinit(rt);
    var errors_index: u64 = 0;
    while (!std.mem.eql(u8, program_info.path_of(module_records.info_of(rt, errors_index)), "node:internal/errors")) {
        errors_index += 1;
    }
    module_records.record_of(rt, errors_index).status = .evaluated;

    const fs = modules.export_of("node:fs", "default");
    var temporary = testing.tmpDir(.{});
    defer temporary.cleanup();
    var relative_buffer: [256]u8 = undefined;
    const relative = try std.fmt.bufPrint(&relative_buffer, ".zig-cache/tmp/{s}", .{temporary.sub_path});
    const real = try call_method(rt, fs, "realpathSync", &.{test_runtime.text(rt, relative)});
    var root_bytes: std.ArrayList(u8) = .empty;
    defer root_bytes.deinit(testing.allocator);
    try string.append_utf8(rt, &root_bytes, testing.allocator, real, false);
    // The compiler joins module paths with slashes, which Windows takes too.
    std.mem.replaceScalar(u8, root_bytes.items, '\\', '/');
    const root = root_bytes.items;
    var path_buffer: [4096]u8 = undefined;
    const recursive = object.create_plain_object(rt);
    try object.set_property(rt, recursive, define.key_of(rt, "recursive"), value_module.true_value);
    for ([_][]const u8{ "app/src", "app/node_modules/pkg", "app/node_modules/@scope/named" }) |folder| {
        const path = try std.fmt.bufPrint(&path_buffer, "{s}/{s}", .{ root, folder });
        _ = try call_method(rt, fs, "mkdirSync", &.{ test_runtime.text(rt, path), recursive });
    }
    const there_path = try std.fmt.bufPrint(&path_buffer, "{s}/app/src/there.js", .{root});
    _ = try call_method(rt, fs, "writeFileSync", &.{ test_runtime.text(rt, there_path), test_runtime.text(rt, "") });

    var referrer_buffer: [4096]u8 = undefined;
    const referrer = try std.fmt.bufPrint(&referrer_buffer, "{s}/app/src/main.js", .{root});
    var buffer: [4096]u8 = undefined;
    var expected_buffer: [4096]u8 = undefined;
    const there = try std.fmt.bufPrint(&expected_buffer, "{s}/app/src/there.js", .{root});
    try testing.expectEqualStrings(there, elements.find_unloadable(rt, &buffer, referrer, "./there.js").not_compiled_file);
    // An absolute path is a specifier only where it starts with a slash. On Windows the folder
    // starts with a drive letter, which node reads as a URL scheme, not as a path.
    if (std.mem.startsWith(u8, there, "/")) {
        try testing.expectEqualStrings(there, elements.find_unloadable(rt, &buffer, referrer, there).not_compiled_file);
    }
    const gone = try std.fmt.bufPrint(&expected_buffer, "{s}/app/lib/gone.js", .{root});
    try testing.expectEqualStrings(gone, elements.find_unloadable(rt, &buffer, referrer, "../lib/gone.js").missing_file);
    try testing.expectEqualStrings("pkg/deep/file.js", elements.find_unloadable(rt, &buffer, referrer, "pkg/deep/file.js").not_compiled_package);
    try testing.expectEqualStrings("@scope/named/x.js", elements.find_unloadable(rt, &buffer, referrer, "@scope/named/x.js").not_compiled_package);
    try testing.expectEqualStrings("@scope/other", elements.find_unloadable(rt, &buffer, referrer, "@scope/other/x.js").missing_package);
    try testing.expectEqualStrings("no-such-package-anywhere", elements.find_unloadable(rt, &buffer, referrer, "no-such-package-anywhere/a").missing_package);
    try testing.expectEqualStrings("lone", elements.find_unloadable(rt, &buffer, "main.js", "lone").missing_package);

    const main_index: u64 = if (errors_index == 0) 1 else 0;
    modules.program.modules[main_index].path_address = @intFromPtr(referrer.ptr);
    modules.program.modules[main_index].path_length = referrer.len;
    const Case = struct { specifier: []const u8, name: []const u8, code: []const u8, start: []const u8 };
    const cases = [_]Case{
        .{ .specifier = "../lib/gone.js", .name = "Error", .code = "ERR_MODULE_NOT_FOUND", .start = "Cannot find module '" },
        .{ .specifier = "no-such-package-anywhere", .name = "Error", .code = "ERR_MODULE_NOT_FOUND", .start = "Cannot find package 'no-such-package-anywhere' imported from " },
        .{ .specifier = "pkg", .name = "EvalError", .code = "", .start = "jsn cannot load a module at run time that it did not compile: 'pkg'" },
    };
    for (cases) |case| {
        for ([_]bool{ false, true }) |source_phase| {
            const specifier = test_runtime.text(rt, case.specifier);
            const rejected = if (source_phase)
                elements.jsn_dynamic_import_source_specifier(rt, main_index, specifier, value_module.undefined_value)
            else
                elements.jsn_dynamic_import_specifier(rt, main_index, specifier, value_module.undefined_value);
            const state = promise.promise_of(rejected);
            state.is_handled = 1;
            try testing.expect(promise.run_jobs(rt) == null);
            const name = test_runtime.outcome_of(rt, object.get_property(rt, state.result, define.key_of(rt, "name")));
            try test_runtime.expect_text(rt, name, case.name);
            if (case.code.len > 0) {
                const code = test_runtime.outcome_of(rt, object.get_property(rt, state.result, define.key_of(rt, "code")));
                try test_runtime.expect_text(rt, code, case.code);
            }
            const message = try object.get_property(rt, state.result, define.key_of(rt, "message"));
            var bytes: std.ArrayList(u8) = .empty;
            defer bytes.deinit(testing.allocator);
            try string.append_utf8(rt, &bytes, testing.allocator, message, false);
            try testing.expect(std.mem.startsWith(u8, bytes.items, case.start));
        }
    }
    // A JavaScript file that is there: import() cannot compile it, and import.source() rejects
    // with node's ERR_SOURCE_PHASE_NOT_DEFINED, since a JavaScript module has no source object.
    const source_rejected = elements.jsn_dynamic_import_source_specifier(rt, main_index, test_runtime.text(rt, "./there.js"), value_module.undefined_value);
    const source_state = promise.promise_of(source_rejected);
    source_state.is_handled = 1;
    try testing.expect(promise.run_jobs(rt) == null);
    const source_code = test_runtime.outcome_of(rt, object.get_property(rt, source_state.result, define.key_of(rt, "code")));
    try test_runtime.expect_text(rt, source_code, "ERR_SOURCE_PHASE_NOT_DEFINED");
}

//
// Checks platform_path writes a slash-joined path with backslashes on Windows, as node's
// fileURLToPath does, leaves it as it is elsewhere, and leaves a path longer than the buffer.
//
test "platform_path writes a path as node does for the platform" {
    var platform: platform_module.Platform = undefined;
    const rt = create_test_runtime(&platform);
    defer _ = realm.destroy_runtime(rt);
    var buffer: [32]u8 = undefined;
    const os = rt.platform.os;
    defer rt.platform.os = os;
    rt.platform.os = .linux;
    try testing.expectEqualStrings("/work/a.js", elements.platform_path(rt, &buffer, "/work/a.js"));
    rt.platform.os = .windows;
    try testing.expectEqualStrings("D:\\work\\lib\\a.js", elements.platform_path(rt, &buffer, "D:/work/lib/a.js"));
    const long = "D:/" ++ "x" ** 40;
    try testing.expectEqualStrings(long, elements.platform_path(rt, &buffer, long));
}
