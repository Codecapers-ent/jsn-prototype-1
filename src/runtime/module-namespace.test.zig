//
// Tests module-namespace.zig.
//

const std = @import("std");
const define = @import("builtins/define.zig");
const module_namespace = @import("module-namespace.zig");
const module_records = @import("module-records.zig");
const object = @import("object.zig");
const program_info = @import("program-info.zig");
const test_runtime = @import("test-runtime.zig");
const value_module = @import("value.zig");

const testing = std.testing;
const ExportInfo = program_info.ExportInfo;
const ModuleInfo = program_info.ModuleInfo;
const Value = value_module.Value;

//
// A ProgramInfo followed by its module records, as the linker lays them out.
//
const ThreeModules = extern struct {
    program: program_info.ProgramInfo,
    modules: [3]ModuleInfo,
};

//
// An export of the global slot `slot` by the name `name`.
//
fn global_export(name: []const u8, slot: u64) ExportInfo {
    return .{
        .name_address = @intFromPtr(name.ptr),
        .name_length = name.len,
        .kind = program_info.export_kind_global,
        .module_index = 0,
        .slot = slot,
    };
}

//
// A module at `path` exporting `exports`.
//
fn module_exporting(path: []const u8, exports: []const ExportInfo) ModuleInfo {
    return .{
        .instantiate_info = 0,
        .body_info = 0,
        .flags = 0,
        .path_address = @intFromPtr(path.ptr),
        .path_length = path.len,
        .requested_modules_address = 0,
        .requested_module_count = 0,
        .environment_cell_address = 0,
        .exports_address = @intFromPtr(exports.ptr),
        .export_count = exports.len,
    };
}

//
// The exports of the three modules of three_modules.
//
const Exports = struct {
    with_default: [3]ExportInfo,
    without_default: [1]ExportInfo,
    marked: [2]ExportInfo,

    fn init(self: *Exports) void {
        // The linker sorts exported names in code unit order.
        self.with_default = .{ global_export("Zeta", 2), global_export("default", 0), global_export("double", 1) };
        self.without_default = .{global_export("double", 1)};
        self.marked = .{ global_export("__esModule", 2), global_export("default", 0) };
    }
};

//
// Returns a program of three modules: one with a default export, one without, and one that
// exports "__esModule" itself.
//
fn three_modules(globals: []u64, exports: *const Exports) ThreeModules {
    return .{
        .program = .{
            .module_count = 3,
            .globals_address = @intFromPtr(globals.ptr),
            .globals_count = globals.len,
            .relocations_address = 0,
            .relocation_count = 0,
            .linked_image_base = 0,
        },
        .modules = .{
            module_exporting("/app/a.js", &exports.with_default),
            module_exporting("/app/b.js", &exports.without_default),
            module_exporting("/app/c.js", &exports.marked),
        },
    };
}

//
// Checks the names of a namespace object, in order.
//
fn expect_names(rt: anytype, namespace: Value, expected: []const []const u8) !void {
    const keys = object.keys_of(try object.own_property_keys(rt, namespace));
    // The last key is Symbol.toStringTag.
    try testing.expectEqual(expected.len + 1, keys.len);
    for (expected, keys[0..expected.len]) |name, key| {
        try test_runtime.expect_text(rt, .{ .value = key }, name);
    }
}

//
// Checks create_require_facade adds "__esModule", true, in code unit order to the namespace of a
// module with a default export, and gives the module's own namespace object for a module with no
// default export and for one that exports "__esModule" itself, as node's require does.
//
test "create_require_facade marks an ES module with a default export" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    var globals = [_]u64{ test_runtime.number(1), test_runtime.number(2), value_module.false_value };
    var exports: Exports = undefined;
    exports.init();
    var program = three_modules(&globals, &exports);
    rt.program = &program.program;
    module_records.init_module_records(rt);
    defer module_records.deinit_module_records(rt);

    const facade = module_namespace.create_require_facade(rt, 0);
    try testing.expect(facade != module_records.namespace_of(rt, 0));
    try expect_names(rt, facade, &.{ "Zeta", "__esModule", "default", "double" });
    try testing.expectEqual(value_module.true_value, try object.get_property(rt, facade, define.key_of(rt, "__esModule")));
    try testing.expectEqual(test_runtime.number(1), try object.get_property(rt, facade, define.key_of(rt, "default")));
    try testing.expectEqual(test_runtime.number(2), try object.get_property(rt, facade, define.key_of(rt, "double")));
    try testing.expectEqual(value_module.false_value, try object.get_property(rt, facade, define.key_of(rt, "Zeta")));
    try testing.expect(!try object.is_extensible(rt, facade));

    const plain = module_namespace.create_namespace(rt, 0);
    try expect_names(rt, plain, &.{ "Zeta", "default", "double" });
    try testing.expectEqual(value_module.undefined_value, try object.get_property(rt, plain, define.key_of(rt, "__esModule")));

    try testing.expectEqual(module_records.namespace_of(rt, 1), module_namespace.create_require_facade(rt, 1));
    try testing.expectEqual(module_records.namespace_of(rt, 2), module_namespace.create_require_facade(rt, 2));
}

//
// Checks "__esModule" goes last when every exported name sorts before it.
//
test "create_require_facade puts __esModule last after names that sort first" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const only = [_]ExportInfo{global_export("A", 1)};
    var globals = [_]u64{ test_runtime.number(1), test_runtime.number(2), value_module.false_value };
    var exports: Exports = undefined;
    exports.init();
    var program = three_modules(&globals, &exports);
    program.modules[0] = module_exporting("/app/a.js", &only);
    rt.program = &program.program;
    module_records.init_module_records(rt);
    defer module_records.deinit_module_records(rt);

    const facade = module_namespace.__create(rt, 0, true);
    try expect_names(rt, facade, &.{ "A", "__esModule" });
    try testing.expectEqual(value_module.true_value, try object.get_property(rt, facade, define.key_of(rt, "__esModule")));
    try testing.expectEqual(test_runtime.number(2), try object.get_property(rt, facade, define.key_of(rt, "A")));
}

//
// Checks an exported name that is an array index, as `export { a as "0" }` gives, is found by
// its index key and listed as its name.
//
test "a namespace finds an exported name that is an array index" {
    var host: test_runtime.TestRuntime = undefined;
    host.init();
    defer host.deinit();
    const rt = host.rt;
    const indexed = [_]ExportInfo{ global_export("0", 0), global_export("1", 1) };
    var globals = [_]u64{ test_runtime.number(5), test_runtime.number(6), value_module.false_value };
    var exports: Exports = undefined;
    exports.init();
    var program = three_modules(&globals, &exports);
    program.modules[0] = module_exporting("/app/a.js", &indexed);
    rt.program = &program.program;
    module_records.init_module_records(rt);
    defer module_records.deinit_module_records(rt);

    const namespace = module_namespace.create_namespace(rt, 0);
    // The names are index keys, which own_property_keys gives as they are.
    const keys = object.keys_of(try object.own_property_keys(rt, namespace));
    try testing.expectEqual(@as(usize, 3), keys.len);
    try testing.expectEqual(object.index_key(0), keys[0]);
    try testing.expectEqual(object.index_key(1), keys[1]);
    try testing.expectEqual(test_runtime.number(5), try object.get_property(rt, namespace, object.index_key(0)));
    try testing.expectEqual(test_runtime.number(6), try object.get_property(rt, namespace, define.key_of(rt, "1")));
    try testing.expectEqual(value_module.undefined_value, try object.get_property(rt, namespace, object.index_key(2)));
    try testing.expect(!try object.delete(rt, namespace, object.index_key(0)));
    try testing.expect(try object.delete(rt, namespace, object.index_key(2)));
}
