//
// Tests what module-resolution.zig reads of the second argument of require.resolve and of the argument
// of createRequire.
// exports-elements.test.zig checks what import() gives for each kind of specifier, and
// node-commonjs.test.zig what require does. The programs in examples/modules and
// examples/module-formats check them against node.
//

const std = @import("std");
const array = @import("array.zig");
const esm_resolve = @import("builtins/node-esm-resolve.zig");
const module_records = @import("module-records.zig");
const module_resolution = @import("module-resolution.zig");
const object = @import("object.zig");
const package_json = @import("builtins/node-package-json.zig");
const program_info = @import("program-info.zig");
const test_runtime = @import("test-runtime.zig");
const value_module = @import("value.zig");

const testing = std.testing;

test "option_paths_of gives the folders of the paths option" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const os = rt.platform.os;
    defer rt.platform.os = os;
    rt.platform.os = .linux;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const resolver: esm_resolve.Resolver = .{
        .rt = rt,
        .state = value_module.undefined_value,
        .arena = arena.allocator(),
        .conditions = &.{},
    };
    const none = value_module.undefined_value;
    try testing.expectEqual(null, try module_resolution.option_paths_of(&resolver, "a", none));
    const options = object.create_plain_object(rt);
    try testing.expectEqual(null, try module_resolution.option_paths_of(&resolver, "a", options));
    const paths = array.create_array(rt, 0);
    array.append(rt, paths, package_json.text_value(rt, "/app/lib"));
    array.append(rt, paths, package_json.text_value(rt, "/app"));
    try object.set_property(rt, options, object.key_from_bytes(rt, "paths"), paths);
    try testing.expectEqualDeep(
        @as(?[]const []const u8, &.{ "/app/lib", "/app" }),
        try module_resolution.option_paths_of(&resolver, "./a", options),
    );
    try testing.expectEqualDeep(
        @as(?[]const []const u8, &.{ "/app/lib/node_modules", "/app/node_modules", "/node_modules" }),
        try module_resolution.option_paths_of(&resolver, "a", options),
    );
}

//
// Checks the path createRequire makes a require for, on each system.
//
test "created_require_path reads paths and file URLs" {
    const TestProgram = extern struct {
        program: program_info.ProgramInfo,
        modules: [1]program_info.ModuleInfo,
    };
    var program: TestProgram = .{
        .program = .{
            .module_count = 1,
            .globals_address = 0,
            .globals_count = 0,
            .relocations_address = 0,
            .relocation_count = 0,
            .linked_image_base = 0,
        },
        .modules = .{.{
            .instantiate_info = 0,
            .body_info = 0,
            .flags = 0,
            .path_address = @intFromPtr("/app/main.mjs"),
            .path_length = "/app/main.mjs".len,
            .requested_modules_address = 0,
            .requested_module_count = 0,
            .environment_cell_address = 0,
            .exports_address = 0,
            .export_count = 0,
        }},
    };
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    rt.program = &program.program;
    module_records.init_module_records(rt);
    defer module_records.deinit_module_records(rt);
    const state = try package_json.make_resolver_state(rt, object.create_plain_object(rt));
    module_records.table_of(rt).resolver_state = state;
    const os = rt.platform.os;
    defer rt.platform.os = os;
    const System = @TypeOf(rt.platform.os);
    const cases = [_]struct { System, []const u8, []const u8 }{
        .{ .linux, "/app/main.mjs", "/app/main.mjs" },
        .{ .linux, "/app//lib/../", "/app/noop.js" },
        .{ .linux, "file:///with%20space/main.mjs?a#b", "/with space/main.mjs" },
        .{ .linux, "file:///app/", "/app/noop.js" },
        .{ .windows, "C:\\app\\main.mjs", "C:\\app\\main.mjs" },
        .{ .windows, "C:\\app\\", "C:\\app\\noop.js" },
        .{ .windows, "file:///C:/app/main.mjs", "C:\\app\\main.mjs" },
    };
    for (cases) |case| {
        rt.platform.os = case[0];
        const path = try module_resolution.created_require_path(rt, package_json.text_value(rt, case[1]));
        try test_runtime.expect_text(rt, .{ .value = path }, case[2]);
    }
}
