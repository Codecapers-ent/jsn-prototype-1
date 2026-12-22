//
// Tests module-linker.zig: the id bases, export resolution through local, indirect and star
// exports, the errors for missing and ambiguous names, the namespace names and the check order.
//

const std = @import("std");
const diagnostic_module = @import("diagnostic.zig");
const ir = @import("ir.zig");
const lower_module = @import("lower-module.zig");
const module_linker = @import("module-linker.zig");

const testing = std.testing;
const Allocator = std.mem.Allocator;
const LoweredModule = lower_module.LoweredModule;
const ModuleDiagnostic = diagnostic_module.ModuleDiagnostic;
const ModuleInput = module_linker.ModuleInput;
const ModuleLink = module_linker.ModuleLink;

//
// A lowered module with only the fields module-linker.zig reads filled in. The functions and data
// blobs are left undefined because only their counts are read.
//
const TestModule = struct {
    function_count: u32 = 1,
    data_count: u32 = 1,
    global_count: u32 = 1,
    namespace_global: ir.GlobalId = 0,
    import_bindings: []const lower_module.ImportBinding = &.{},
    requested_modules: []const lower_module.ModuleRequest = &.{},
    local_exports: []const lower_module.LocalExport = &.{},
    indirect_exports: []const lower_module.IndirectExport = &.{},
    star_exports: []const lower_module.StarExport = &.{},
};

//
// Room for the undefined functions and blobs of every test module.
//
var undefined_functions: [8]lower_module.LoweredFunction = undefined;
var undefined_blobs: [8]ir.DataBlob = undefined;

//
// Returns the LoweredModule a TestModule describes.
//
fn lowered(module: TestModule) LoweredModule {
    return .{
        .functions = undefined_functions[0..module.function_count],
        .data_blobs = undefined_blobs[0..module.data_count],
        .global_count = module.global_count,
        .import_bindings = @constCast(module.import_bindings),
        .data_patches = &.{},
        .instantiate_info = 0,
        .body_info = 0,
        .has_top_level_await = false,
        .namespace_global = module.namespace_global,
        .requested_modules = @constCast(module.requested_modules),
        .local_exports = @constCast(module.local_exports),
        .indirect_exports = @constCast(module.indirect_exports),
        .star_exports = @constCast(module.star_exports),
    };
}

//
// Returns a static request for `specifier`.
//
fn request(specifier: []const u8) lower_module.ModuleRequest {
    return .{
        .specifier = @constCast(specifier),
        .location = at(1, 1),
        .is_static = true,
    };
}

//
// Returns a location.
//
fn at(line: u64, column: u64) diagnostic_module.SourceLocation {
    return .{
        .line = line,
        .column = column,
    };
}

//
// Returns a named import of `name` from request `request_index`.
//
fn import_named(request_index: u32, name: []const u8, line: u64) lower_module.ImportBinding {
    return .{
        .request = request_index,
        .import_name = @constCast(name),
        .location = at(line, 10),
    };
}

//
// Returns a local export of `name` from the module-local cell `global`.
//
fn export_local(name: []const u8, global: ir.GlobalId) lower_module.LocalExport {
    return .{
        .export_name = @constCast(name),
        .global = global,
        .location = at(1, 1),
    };
}

//
// Returns an indirect export of `name` as `import_name` of request `request_index`.
//
fn export_from(
    name: []const u8,
    request_index: u32,
    import_name: ?[]const u8,
    line: u64,
) lower_module.IndirectExport {
    return .{
        .export_name = @constCast(name),
        .request = request_index,
        .import_name = @constCast(import_name),
        .location = at(line, 3),
    };
}

//
// Returns an `export *` of request `request_index`.
//
fn export_star(request_index: u32) lower_module.StarExport {
    return .{
        .request = request_index,
        .location = at(1, 1),
    };
}

//
// Links `modules`, whose requests name the modules in `requests`, and returns the result, or the
// error with its diagnostic.
//
fn link_all(
    lowered_modules: []const LoweredModule,
    requests: []const []const u32,
    link: *ModuleLink,
    module_diagnostic: *ModuleDiagnostic,
) !void {
    var inputs: [8]ModuleInput = undefined;
    for (lowered_modules, requests, 0..) |*module, request_modules, index| {
        inputs[index] = .{
            .lowered = module,
            .request_modules = request_modules,
        };
    }
    try module_linker.link_modules(
        testing.allocator,
        inputs[0..lowered_modules.len],
        link,
        module_diagnostic,
    );
}

test "link_modules gives every module its bases and maps imports to the exporter's cell" {
    const modules = [_]LoweredModule{
        lowered(.{
            .function_count = 2,
            .data_count = 3,
            .global_count = 3,
            .namespace_global = 1,
            .import_bindings = &.{import_named(0, "x", 2)},
            .requested_modules = &.{request("./b.js")},
        }),
        lowered(.{
            .function_count = 4,
            .data_count = 1,
            .global_count = 3,
            .namespace_global = 0,
            .local_exports = &.{export_local("x", 2)},
        }),
    };
    var link: ModuleLink = undefined;
    var module_diagnostic: ModuleDiagnostic = undefined;
    try link_all(&modules, &.{ &.{1}, &.{} }, &link, &module_diagnostic);
    defer module_linker.free_module_link(testing.allocator, &link);

    try testing.expectEqualSlices(u32, &.{ 0, 2, 6 }, link.function_bases);
    try testing.expectEqualSlices(u32, &.{ 0, 3, 4 }, link.data_bases);
    try testing.expectEqualSlices(u32, &.{ 0, 2, 5 }, link.global_bases);
    try testing.expectEqual(@as(u32, 3), module_linker.program_function(&link, 1, 1));
    try testing.expectEqual(@as(u32, 3), module_linker.program_data(&link, 1, 0));
    try testing.expectEqual(@as(u32, 4), module_linker.program_global(&link, 1, 2));
    try testing.expectEqual(@as(u32, 0), module_linker.program_global(&link, 0, 1));
    try testing.expectEqual(@as(u32, 4), module_linker.program_global(&link, 0, 0));
    const exports = module_linker.module_exports(&link, 1);
    try testing.expectEqual(@as(usize, 1), exports.len);
    try testing.expectEqualStrings("x", exports[0].name);
    try testing.expectEqual(module_linker.ExportKind.binding, exports[0].kind);
    try testing.expectEqual(@as(u32, 4), exports[0].global);
    try testing.expectEqual(@as(usize, 0), module_linker.module_exports(&link, 0).len);
}

test "link_modules follows indirect exports, namespaces and export * to their binding" {
    //
    // a: import { x, ns, all, inner } from "./b.js"; import * as whole from "./c.js"
    // b: export { y as x } from "./c.js"; export * as ns from "./c.js"; export * from "./c.js";
    //    import * as inner from "./c.js"; export { inner }
    // c: export let y; export let z; export default 1
    //
    const modules = [_]LoweredModule{
        lowered(.{
            .global_count = 6,
            .namespace_global = 5,
            .import_bindings = &.{
                import_named(0, "x", 1),
                import_named(0, "ns", 1),
                import_named(0, "z", 1),
                import_named(0, "inner", 1),
                .{
                    .request = 1,
                    .import_name = null,
                    .location = at(2, 1),
                },
            },
            .requested_modules = &.{ request("./b.js"), request("./c.js") },
        }),
        lowered(.{
            .global_count = 2,
            .namespace_global = 1,
            .import_bindings = &.{.{
                .request = 0,
                .import_name = null,
                .location = at(4, 1),
            }},
            .requested_modules = &.{request("./c.js")},
            .local_exports = &.{export_local("inner", 0)},
            .indirect_exports = &.{
                export_from("x", 0, "y", 1),
                export_from("ns", 0, null, 2),
            },
            .star_exports = &.{export_star(0)},
        }),
        lowered(.{
            .global_count = 4,
            .namespace_global = 0,
            .local_exports = &.{
                export_local("y", 1),
                export_local("z", 2),
                export_local("default", 3),
            },
        }),
    };
    var link: ModuleLink = undefined;
    var module_diagnostic: ModuleDiagnostic = undefined;
    try link_all(&modules, &.{ &.{ 1, 2 }, &.{2}, &.{} }, &link, &module_diagnostic);
    defer module_linker.free_module_link(testing.allocator, &link);

    //
    // Cells: a owns 0 (its namespace), b owns 1, c owns 2 to 5 (namespace, y, z, default).
    //
    try testing.expectEqualSlices(u32, &.{ 0, 1, 2, 6 }, link.global_bases);
    try testing.expectEqualSlices(u32, &.{ 3, 2, 4, 2, 2 }, link.import_globals[0..5]);
    try testing.expectEqual(@as(u32, 2), link.import_globals[5]);

    const b_exports = module_linker.module_exports(&link, 1);
    try testing.expectEqual(@as(usize, 5), b_exports.len);
    try testing.expectEqualStrings("inner", b_exports[0].name);
    try testing.expectEqualStrings("ns", b_exports[1].name);
    try testing.expectEqual(module_linker.ExportKind.namespace, b_exports[1].kind);
    try testing.expectEqual(@as(u32, 2), b_exports[1].module);
    try testing.expectEqualStrings("x", b_exports[2].name);
    try testing.expectEqualStrings("y", b_exports[3].name);
    try testing.expectEqualStrings("z", b_exports[4].name);
    try testing.expectEqual(@as(u32, 4), b_exports[4].global);
    const c_exports = module_linker.module_exports(&link, 2);
    try testing.expectEqual(@as(usize, 3), c_exports.len);
    try testing.expectEqualStrings("default", c_exports[0].name);
}

test "link_modules reports a missing export at the import that names it" {
    const modules = [_]LoweredModule{
        lowered(.{
            .global_count = 2,
            .import_bindings = &.{import_named(0, "missing", 7)},
            .requested_modules = &.{request("./b.js")},
        }),
        lowered(.{}),
    };
    var link: ModuleLink = undefined;
    var module_diagnostic: ModuleDiagnostic = undefined;
    try testing.expectError(
        error.InvalidProgram,
        link_all(&modules, &.{ &.{1}, &.{} }, &link, &module_diagnostic),
    );
    try testing.expectEqual(@as(u32, 0), module_diagnostic.module_index);
    try testing.expectEqual(@as(u64, 7), module_diagnostic.diagnostic.location.line);
    try testing.expectEqualStrings(
        module_linker.missing_export_message,
        module_diagnostic.diagnostic.message,
    );
}

test "link_modules reports an ambiguous export * and a default that export * leaves out" {
    //
    // a: import { x } from "./b.js"   b: export * from "./c.js"; export * from "./d.js"
    // c and d: export let x
    //
    const star_both = [_]lower_module.StarExport{ export_star(0), export_star(1) };
    var modules = [_]LoweredModule{
        lowered(.{
            .global_count = 2,
            .import_bindings = &.{import_named(0, "x", 3)},
            .requested_modules = &.{request("./b.js")},
        }),
        lowered(.{
            .requested_modules = &.{ request("./c.js"), request("./d.js") },
            .star_exports = &star_both,
        }),
        lowered(.{
            .global_count = 2,
            .local_exports = &.{export_local("x", 1)},
        }),
        lowered(.{
            .global_count = 2,
            .local_exports = &.{ export_local("x", 1), export_local("default", 1) },
        }),
    };
    const requests = [_][]const u32{ &.{1}, &.{ 2, 3 }, &.{}, &.{} };
    var link: ModuleLink = undefined;
    var module_diagnostic: ModuleDiagnostic = undefined;
    try testing.expectError(
        error.InvalidProgram,
        link_all(&modules, &requests, &link, &module_diagnostic),
    );
    try testing.expectEqualStrings(
        module_linker.ambiguous_export_message,
        module_diagnostic.diagnostic.message,
    );
    try testing.expectEqual(@as(u64, 3), module_diagnostic.diagnostic.location.line);

    //
    // The same import from a module that re-exports the ambiguity through one more `export *`
    // is ambiguous too.
    //
    var through = [_]LoweredModule{
        lowered(.{
            .global_count = 2,
            .import_bindings = &.{import_named(0, "x", 4)},
            .requested_modules = &.{request("./e.js")},
        }),
        modules[1],
        modules[2],
        modules[3],
        lowered(.{
            .requested_modules = &.{request("./b.js")},
            .star_exports = &.{export_star(0)},
        }),
    };
    const through_requests = [_][]const u32{ &.{4}, &.{ 2, 3 }, &.{}, &.{}, &.{1} };
    try testing.expectError(
        error.InvalidProgram,
        link_all(&through, &through_requests, &link, &module_diagnostic),
    );
    try testing.expectEqualStrings(
        module_linker.ambiguous_export_message,
        module_diagnostic.diagnostic.message,
    );

    //
    // `default` never comes through export *, and b's namespace leaves the ambiguous x out.
    //
    modules[0] = lowered(.{
        .global_count = 2,
        .import_bindings = &.{import_named(0, "default", 5)},
        .requested_modules = &.{request("./b.js")},
    });
    try testing.expectError(
        error.InvalidProgram,
        link_all(&modules, &requests, &link, &module_diagnostic),
    );
    try testing.expectEqual(@as(u64, 5), module_diagnostic.diagnostic.location.line);
    modules[0] = lowered(.{
        .requested_modules = &.{request("./b.js")},
    });
    try link_all(&modules, &requests, &link, &module_diagnostic);
    defer module_linker.free_module_link(testing.allocator, &link);
    try testing.expectEqual(@as(usize, 0), module_linker.module_exports(&link, 1).len);
    try testing.expectEqual(@as(usize, 2), module_linker.module_exports(&link, 3).len);
}

test "link_modules accepts one binding that two export * entries provide" {
    //
    // a: import { x } from "./b.js"   b: export * from "./c.js"; export * from "./d.js"
    // c: export let x   d: export * from "./c.js"
    //
    const modules = [_]LoweredModule{
        lowered(.{
            .global_count = 2,
            .import_bindings = &.{import_named(0, "x", 1)},
            .requested_modules = &.{request("./b.js")},
        }),
        lowered(.{
            .requested_modules = &.{ request("./c.js"), request("./d.js") },
            .star_exports = &.{ export_star(0), export_star(1) },
        }),
        lowered(.{
            .global_count = 2,
            .local_exports = &.{export_local("x", 1)},
        }),
        lowered(.{
            .requested_modules = &.{request("./c.js")},
            .star_exports = &.{export_star(0)},
        }),
    };
    var link: ModuleLink = undefined;
    var module_diagnostic: ModuleDiagnostic = undefined;
    try link_all(&modules, &.{ &.{1}, &.{ 2, 3 }, &.{}, &.{2} }, &link, &module_diagnostic);
    defer module_linker.free_module_link(testing.allocator, &link);
    try testing.expectEqual(link.global_bases[2] + 1, link.import_globals[0]);
    try testing.expectEqual(@as(usize, 1), module_linker.module_exports(&link, 1).len);
}

test "link_modules resolves a re-exported namespace import to the namespace it names" {
    //
    // a: export * from "./b.js"; export * from "./c.js"
    // b, c: import * as ns from "./d.js"; export { ns }   d: (empty)
    //
    const namespace_import: lower_module.ImportBinding = .{
        .request = 0,
        .import_name = null,
        .location = at(1, 8),
    };
    const modules = [_]LoweredModule{
        lowered(.{
            .requested_modules = &.{ request("./b.js"), request("./c.js") },
            .star_exports = &.{ export_star(0), export_star(1) },
        }),
        lowered(.{
            .global_count = 2,
            .import_bindings = &.{namespace_import},
            .requested_modules = &.{request("./d.js")},
            .local_exports = &.{export_local("ns", 0)},
        }),
        lowered(.{
            .global_count = 2,
            .import_bindings = &.{namespace_import},
            .requested_modules = &.{request("./d.js")},
            .local_exports = &.{export_local("ns", 0)},
        }),
        lowered(.{}),
    };
    var inputs: [4]ModuleInput = undefined;
    const requests = [_][]const u32{ &.{ 1, 2 }, &.{3}, &.{3}, &.{} };
    for (&modules, requests, 0..) |*module, request_modules, index| {
        inputs[index] = .{
            .lowered = module,
            .request_modules = request_modules,
        };
    }
    var state: module_linker.ResolveState = .{
        .modules = &inputs,
        .resolve_set = .empty,
    };
    defer state.resolve_set.deinit(testing.allocator);
    try testing.expectEqual(
        module_linker.Resolution{
            .binding = .{ .module = 3, .local = module_linker.namespace_local },
        },
        try module_linker.resolve_export(testing.allocator, &state, 0, "ns"),
    );
}

test "link_modules ends a cycle of re-exports and checks every indirect export" {
    //
    // a: export { x } from "./b.js"   b: export { x } from "./a.js"; export * from "./a.js"
    //
    const modules = [_]LoweredModule{
        lowered(.{
            .requested_modules = &.{request("./b.js")},
            .indirect_exports = &.{export_from("x", 0, "x", 6)},
        }),
        lowered(.{
            .requested_modules = &.{request("./a.js")},
            .indirect_exports = &.{export_from("x", 0, "x", 2)},
            .star_exports = &.{export_star(0)},
        }),
    };
    var link: ModuleLink = undefined;
    var module_diagnostic: ModuleDiagnostic = undefined;
    try testing.expectError(
        error.InvalidProgram,
        link_all(&modules, &.{ &.{1}, &.{0} }, &link, &module_diagnostic),
    );
    try testing.expectEqual(@as(u32, 1), module_diagnostic.module_index);
    try testing.expectEqual(@as(u64, 2), module_diagnostic.diagnostic.location.line);
}

test "__link_modules_order walks static requests depth first and appends the rest" {
    //
    // 0 requests 1 and 2 statically and 3 only through import(); 1 requests 2; 4 is unreached
    // and requests 0.
    //
    const dynamic: lower_module.ModuleRequest = .{
        .specifier = @constCast("./d.js"),
        .location = at(1, 1),
        .is_static = false,
    };
    const modules = [_]LoweredModule{
        lowered(.{
            .requested_modules = &.{ request("./b.js"), request("./c.js"), dynamic },
        }),
        lowered(.{
            .requested_modules = &.{request("./c.js")},
        }),
        lowered(.{}),
        lowered(.{}),
        lowered(.{
            .requested_modules = &.{request("./a.js")},
        }),
    };
    const requests = [_][]const u32{ &.{ 1, 2, 3 }, &.{2}, &.{}, &.{}, &.{0} };
    var inputs: [5]ModuleInput = undefined;
    for (&modules, requests, 0..) |*module, request_modules, index| {
        inputs[index] = .{
            .lowered = module,
            .request_modules = request_modules,
        };
    }
    const order = try module_linker.__link_modules_order(testing.allocator, &inputs);
    defer testing.allocator.free(order);
    try testing.expectEqualSlices(u32, &.{ 2, 1, 0, 3, 4 }, order);
}

test "patch_module_index names the module itself or the one a request names" {
    const modules = [_]LoweredModule{
        lowered(.{
            .requested_modules = &.{request("./b.js")},
        }),
        lowered(.{}),
    };
    const inputs = [_]ModuleInput{
        .{
            .lowered = &modules[0],
            .request_modules = &.{1},
        },
        .{
            .lowered = &modules[1],
            .request_modules = &.{},
        },
    };
    try testing.expectEqual(@as(u32, 0), module_linker.patch_module_index(&inputs, 0, .own));
    try testing.expectEqual(
        @as(u32, 1),
        module_linker.patch_module_index(&inputs, 0, .{ .request = 0 }),
    );
}

test "is_before_utf16 orders by UTF-16 code units" {
    try testing.expect(module_linker.is_before_utf16("a", "b"));
    try testing.expect(!module_linker.is_before_utf16("b", "a"));
    try testing.expect(module_linker.is_before_utf16("a", "ab"));
    try testing.expect(!module_linker.is_before_utf16("ab", "a"));
    try testing.expect(!module_linker.is_before_utf16("a", "a"));
    try testing.expect(module_linker.is_before_utf16("Z", "\u{e9}"));
    try testing.expect(module_linker.is_before_utf16("\u{e9}", "\u{4e00}"));
    //
    // U+1F600 is the surrogates D83D DE00, so it sorts before U+FF21, though its bytes sort after.
    //
    try testing.expect(module_linker.is_before_utf16("\u{1f600}", "\u{ff21}"));
    try testing.expect(!module_linker.is_before_utf16("\u{ff21}", "\u{1f600}"));
    try testing.expect(module_linker.is_before_utf16("\u{1f600}", "\u{1f601}"));
    //
    // A string cut inside a code point reads as far as it goes.
    //
    try testing.expect(module_linker.is_before_utf16("\xe4", "\xe4\xb8\x80"));
}

test "__exported_names_add appends each name once and leaves out a starred default" {
    var names: std.ArrayList([]const u8) = .empty;
    defer names.deinit(testing.allocator);
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    defer seen.deinit(testing.allocator);
    try module_linker.__exported_names_add(testing.allocator, &names, &seen, "a", true);
    try module_linker.__exported_names_add(testing.allocator, &names, &seen, "a", false);
    try module_linker.__exported_names_add(testing.allocator, &names, &seen, "default", false);
    try module_linker.__exported_names_add(testing.allocator, &names, &seen, "default", true);
    try testing.expectEqual(@as(usize, 2), names.items.len);
    try testing.expectEqualStrings("default", names.items[1]);
}

test "link_modules frees everything when an allocation fails" {
    const modules = [_]LoweredModule{
        lowered(.{
            .global_count = 3,
            .namespace_global = 2,
            .import_bindings = &.{
                import_named(0, "x", 1),
                .{
                    .request = 0,
                    .import_name = null,
                    .location = at(2, 1),
                },
            },
            .requested_modules = &.{request("./b.js")},
            .local_exports = &.{export_local("w", 2)},
            .indirect_exports = &.{export_from("v", 0, "x", 1)},
        }),
        lowered(.{
            .global_count = 2,
            .requested_modules = &.{request("./c.js")},
            .local_exports = &.{export_local("x", 1)},
            .star_exports = &.{export_star(0)},
        }),
        lowered(.{
            .global_count = 2,
            .local_exports = &.{ export_local("y", 1), export_local("z", 1) },
        }),
    };
    const requests = [_][]const u32{ &.{1}, &.{2}, &.{} };
    var inputs: [3]ModuleInput = undefined;
    for (&modules, requests, 0..) |*module, request_modules, index| {
        inputs[index] = .{
            .lowered = module,
            .request_modules = request_modules,
        };
    }
    try testing.checkAllAllocationFailures(testing.allocator, link_and_free, .{@as(
        []const ModuleInput,
        &inputs,
    )});
}

//
// Links `inputs` and frees the result, for checkAllAllocationFailures.
//
fn link_and_free(gpa: Allocator, inputs: []const ModuleInput) !void {
    var link: ModuleLink = undefined;
    var module_diagnostic: ModuleDiagnostic = undefined;
    try module_linker.link_modules(gpa, inputs, &link, &module_diagnostic);
    module_linker.free_module_link(gpa, &link);
}

//
// Three modules for the tests that call resolve_export, exported_names and binding_global
// directly. a exports x of its own, y as z of b, ns as b's namespace, and `export *` from b and
// c; b exports z, s, default and dup; c exports dup from another cell, and t.
//
const resolve_modules = [_]LoweredModule{
    lowered(.{
        .global_count = 3,
        .requested_modules = &.{ request("./b.js"), request("./c.js") },
        .local_exports = &.{export_local("x", 2)},
        .indirect_exports = &.{ export_from("y", 0, "z", 2), export_from("ns", 0, null, 3) },
        .star_exports = &.{ export_star(0), export_star(1) },
    }),
    lowered(.{
        .global_count = 2,
        .namespace_global = 1,
        .local_exports = &.{
            export_local("z", 1),
            export_local("s", 0),
            export_local("default", 0),
            export_local("dup", 0),
        },
    }),
    lowered(.{
        .global_count = 2,
        .local_exports = &.{ export_local("dup", 1), export_local("t", 0) },
    }),
};

//
// The module each request of resolve_modules names.
//
const resolve_requests = [_][]const u32{ &.{ 1, 2 }, &.{}, &.{} };

//
// Returns resolve_modules as link inputs.
//
fn resolve_inputs() [3]ModuleInput {
    var inputs: [3]ModuleInput = undefined;
    for (&resolve_modules, resolve_requests, 0..) |*module, request_modules, index| {
        inputs[index] = .{
            .lowered = module,
            .request_modules = request_modules,
        };
    }
    return inputs;
}

//
// Resolves `name` of module `module_index` of resolve_modules with an empty resolve set.
//
fn resolve_name(module_index: u32, name: []const u8) !module_linker.Resolution {
    const inputs = resolve_inputs();
    var state: module_linker.ResolveState = .{
        .modules = &inputs,
        .resolve_set = .empty,
    };
    defer state.resolve_set.deinit(testing.allocator);
    return module_linker.resolve_export(testing.allocator, &state, module_index, name);
}

//
// Checks every way resolve_export ends: a local export, an indirect export followed to its
// module, an indirect namespace export, a name found through one `export *`, a name two
// `export *` entries give different cells, `default`, which `export *` never provides, and a
// name nothing exports.
//
test "resolve_export follows local, indirect and star exports" {
    try testing.expectEqual(
        module_linker.Resolution{ .binding = .{ .module = 0, .local = 2 } },
        try resolve_name(0, "x"),
    );
    try testing.expectEqual(
        module_linker.Resolution{ .binding = .{ .module = 1, .local = 1 } },
        try resolve_name(0, "y"),
    );
    try testing.expectEqual(
        module_linker.Resolution{
            .binding = .{ .module = 1, .local = module_linker.namespace_local },
        },
        try resolve_name(0, "ns"),
    );
    try testing.expectEqual(
        module_linker.Resolution{ .binding = .{ .module = 1, .local = 0 } },
        try resolve_name(0, "s"),
    );
    try testing.expectEqual(
        module_linker.Resolution{ .binding = .{ .module = 2, .local = 0 } },
        try resolve_name(0, "t"),
    );
    try testing.expectEqual(module_linker.Resolution.ambiguous, try resolve_name(0, "dup"));
    try testing.expectEqual(module_linker.Resolution.not_found, try resolve_name(0, "default"));
    try testing.expectEqual(module_linker.Resolution.not_found, try resolve_name(0, "missing"));
    try testing.expectEqual(
        module_linker.Resolution{ .binding = .{ .module = 1, .local = 0 } },
        try resolve_name(1, "default"),
    );
}

//
// Checks that a module-name pair already in the resolve set resolves to nothing, which is how
// resolve_export ends a cycle of re-exports.
//
test "resolve_export ends a cycle with not_found" {
    const inputs = resolve_inputs();
    var state: module_linker.ResolveState = .{
        .modules = &inputs,
        .resolve_set = .empty,
    };
    defer state.resolve_set.deinit(testing.allocator);

    try state.resolve_set.append(testing.allocator, .{ .module = 0, .name = "x" });
    const resolution = try module_linker.resolve_export(testing.allocator, &state, 0, "x");
    try testing.expectEqual(module_linker.Resolution.not_found, resolution);
    try testing.expectEqual(@as(usize, 1), state.resolve_set.items.len);
}

//
// Lists the exported names of module `module_index` of resolve_modules into `names`, with
// `walked` already in the star set when it is not null.
//
fn list_names(
    module_index: u32,
    walked: ?u32,
    names: *std.ArrayList([]const u8),
) !void {
    const inputs = resolve_inputs();
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    defer seen.deinit(testing.allocator);
    var star_set: std.ArrayList(u32) = .empty;
    defer star_set.deinit(testing.allocator);

    if (walked) |module| {
        try star_set.append(testing.allocator, module);
    }
    try module_linker.exported_names(
        testing.allocator,
        &inputs,
        module_index,
        names,
        &seen,
        &star_set,
    );
}

//
// Checks that exported_names lists a module's own and indirect names first, then each name the
// `export *` entries add once, leaving out their `default`; that the entry module keeps its own
// `default`; and that a module already in the star set adds nothing.
//
test "exported_names lists each name once and skips walked modules" {
    var names: std.ArrayList([]const u8) = .empty;
    defer names.deinit(testing.allocator);

    try list_names(0, null, &names);
    const expected = [_][]const u8{ "x", "y", "ns", "z", "s", "dup", "t" };
    try testing.expectEqual(expected.len, names.items.len);
    for (expected, names.items) |want, got| {
        try testing.expectEqualStrings(want, got);
    }

    names.clearRetainingCapacity();
    try list_names(1, null, &names);
    try testing.expectEqual(@as(usize, 4), names.items.len);
    try testing.expectEqualStrings("default", names.items[2]);

    names.clearRetainingCapacity();
    try list_names(2, 2, &names);
    try testing.expectEqual(@as(usize, 0), names.items.len);
}

//
// Checks that binding_global maps a local cell through the module's global base and maps the
// namespace marker to the module's namespace cell, on a link of resolve_modules.
//
test "binding_global maps local cells and namespaces to program cells" {
    var link: ModuleLink = undefined;
    var module_diagnostic: ModuleDiagnostic = undefined;
    try link_all(&resolve_modules, &resolve_requests, &link, &module_diagnostic);
    defer module_linker.free_module_link(testing.allocator, &link);

    const inputs = resolve_inputs();
    try testing.expectEqual(
        module_linker.program_global(&link, 0, 2),
        module_linker.binding_global(&link, &inputs, .{ .module = 0, .local = 2 }),
    );
    try testing.expectEqual(
        module_linker.program_global(&link, 1, 1),
        module_linker.binding_global(&link, &inputs, .{
            .module = 1,
            .local = module_linker.namespace_local,
        }),
    );
}

//
// Checks that exports sort by UTF-16 code units: a name before a longer one it starts, and a
// code point above U+FFFF before U+E000 to U+FFFF, which byte order puts after it.
//
test "__link_modules_exports_is_before orders exports by UTF-16 code units" {
    const short: module_linker.ResolvedExport = .{
        .name = "a",
        .kind = .binding,
        .module = 0,
        .global = 0,
    };
    var long = short;
    long.name = "ab";
    var astral = short;
    astral.name = "\u{1F600}";
    var private_use = short;
    private_use.name = "\u{E000}";
    try testing.expect(module_linker.__link_modules_exports_is_before({}, short, long));
    try testing.expect(!module_linker.__link_modules_exports_is_before({}, long, short));
    try testing.expect(module_linker.__link_modules_exports_is_before({}, astral, private_use));
    try testing.expect(!module_linker.__link_modules_exports_is_before({}, short, short));
}

//
// Checks that the next code unit is read from one to four bytes of WTF-8, that a code point above
// U+FFFF comes back as its high surrogate and then its low one, and that the end gives null.
//
test "__is_before_utf16_next reads each code unit and then null" {
    const bytes = "a\u{E9}\u{20AC}\u{1F600}";
    var index: usize = 0;
    var low: u16 = 0;
    const units = [_]u16{ 'a', 0xE9, 0x20AC, 0xD83D, 0xDE00 };
    for (units) |unit| {
        try testing.expectEqual(@as(?u16, unit), module_linker.__is_before_utf16_next(
            bytes,
            &index,
            &low,
        ));
    }
    try testing.expectEqual(bytes.len, index);
    try testing.expectEqual(@as(?u16, null), module_linker.__is_before_utf16_next(
        bytes,
        &index,
        &low,
    ));
}

//
// Returns a link with no lists, as link_modules starts one.
//
fn empty_link() ModuleLink {
    return .{
        .function_bases = &.{},
        .data_bases = &.{},
        .global_bases = &.{},
        .import_starts = &.{},
        .import_globals = &.{},
        .export_starts = &.{},
        .exports = &.{},
    };
}

//
// Returns two modules for the tests of the import checks: a imports z, b's namespace and `name`
// from b, and b exports z from its second cell, which is also its namespace cell. It is called
// at comptime only, so the lists it builds are static.
//
fn import_modules(name: []const u8) [2]LoweredModule {
    const namespace_import: lower_module.ImportBinding = .{
        .request = 0,
        .import_name = null,
        .location = at(3, 10),
    };
    return .{
        lowered(.{
            .function_count = 2,
            .data_count = 0,
            .global_count = 5,
            .import_bindings = &.{ import_named(0, "z", 2), namespace_import, import_named(
                0,
                name,
                4,
            ) },
            .requested_modules = &.{request("./b.js")},
        }),
        lowered(.{
            .function_count = 3,
            .data_count = 2,
            .global_count = 2,
            .namespace_global = 1,
            .local_exports = &.{export_local("z", 1)},
        }),
    };
}

//
// The import modules whose imports all resolve.
//
const resolving_import_modules = import_modules("z");

//
// The import modules whose third import names nothing b exports.
//
const missing_import_modules = import_modules("nope");

//
// Checks that the bases count each module's functions, data and non-import globals after the
// modules before it, that the import starts count import bindings, and that every import cell
// starts unset.
//
test "__link_modules_bases gives each module its bases and import start" {
    const modules = resolving_import_modules;
    const inputs = [_]ModuleInput{
        .{ .lowered = &modules[0], .request_modules = &.{1} },
        .{ .lowered = &modules[1], .request_modules = &.{} },
    };
    var link = empty_link();
    defer module_linker.free_module_link(testing.allocator, &link);

    try module_linker.__link_modules_bases(testing.allocator, &inputs, &link);
    try testing.expectEqualSlices(u32, &.{ 0, 2, 5 }, link.function_bases);
    try testing.expectEqualSlices(u32, &.{ 0, 0, 2 }, link.data_bases);
    try testing.expectEqualSlices(u32, &.{ 0, 2, 4 }, link.global_bases);
    try testing.expectEqualSlices(u32, &.{ 0, 3, 3 }, link.import_starts);
    try testing.expectEqual(@as(usize, 3), link.import_globals.len);
    for (link.import_globals) |global| {
        try testing.expectEqual(std.math.maxInt(ir.GlobalId), global);
    }
}

//
// Checks that a namespace import is pointed at the requested module's namespace cell and that
// the named imports are left for __link_modules_check, which then records them, on modules whose
// imports all resolve.
//
test "__link_modules_namespace_imports and __link_modules_check record import cells" {
    const modules = resolving_import_modules;
    const inputs = [_]ModuleInput{
        .{ .lowered = &modules[0], .request_modules = &.{1} },
        .{ .lowered = &modules[1], .request_modules = &.{} },
    };
    var link = empty_link();
    defer module_linker.free_module_link(testing.allocator, &link);
    try module_linker.__link_modules_bases(testing.allocator, &inputs, &link);

    module_linker.__link_modules_namespace_imports(&link, &inputs, 0, inputs[0]);
    const unset = std.math.maxInt(ir.GlobalId);
    try testing.expectEqual(unset, link.import_globals[0]);
    try testing.expectEqual(@as(ir.GlobalId, 3), link.import_globals[1]);
    try testing.expectEqual(unset, link.import_globals[2]);

    var state: module_linker.ResolveState = .{
        .modules = &inputs,
        .resolve_set = .empty,
    };
    defer state.resolve_set.deinit(testing.allocator);
    var module_diagnostic: ModuleDiagnostic = undefined;
    try module_linker.__link_modules_check(
        testing.allocator,
        &state,
        &link,
        0,
        &module_diagnostic,
    );
    try testing.expectEqualSlices(ir.GlobalId, &.{ 3, 3, 3 }, link.import_globals);
}

//
// Checks that __link_modules_check stops at a named import its module does not export, with
// the diagnostic at that import.
//
test "__link_modules_check reports a missing import" {
    const modules = missing_import_modules;
    const inputs = [_]ModuleInput{
        .{ .lowered = &modules[0], .request_modules = &.{1} },
        .{ .lowered = &modules[1], .request_modules = &.{} },
    };
    var link = empty_link();
    defer module_linker.free_module_link(testing.allocator, &link);
    try module_linker.__link_modules_bases(testing.allocator, &inputs, &link);

    var state: module_linker.ResolveState = .{
        .modules = &inputs,
        .resolve_set = .empty,
    };
    defer state.resolve_set.deinit(testing.allocator);
    var module_diagnostic: ModuleDiagnostic = undefined;
    try testing.expectError(error.InvalidProgram, module_linker.__link_modules_check(
        testing.allocator,
        &state,
        &link,
        0,
        &module_diagnostic,
    ));
    try testing.expectEqual(@as(u32, 0), module_diagnostic.module_index);
    try testing.expectEqual(@as(u64, 4), module_diagnostic.diagnostic.location.line);
    try testing.expectEqualStrings(
        module_linker.missing_export_message,
        module_diagnostic.diagnostic.message,
    );
}

//
// Checks each resolution: a binding passes, nothing found gives the missing message and two
// cells give the ambiguous message, each at the given module and location.
//
test "__link_modules_check_resolution reports missing and ambiguous names" {
    var module_diagnostic: ModuleDiagnostic = undefined;
    try module_linker.__link_modules_check_resolution(
        .{ .binding = .{ .module = 0, .local = 0 } },
        0,
        at(1, 1),
        &module_diagnostic,
    );
    try testing.expectError(error.InvalidProgram, module_linker.__link_modules_check_resolution(
        .not_found,
        2,
        at(5, 6),
        &module_diagnostic,
    ));
    try testing.expectEqual(@as(u32, 2), module_diagnostic.module_index);
    try testing.expectEqual(@as(u64, 5), module_diagnostic.diagnostic.location.line);
    try testing.expectEqual(@as(u64, 6), module_diagnostic.diagnostic.location.column);
    try testing.expectEqualStrings(
        module_linker.missing_export_message,
        module_diagnostic.diagnostic.message,
    );
    try testing.expectError(error.InvalidProgram, module_linker.__link_modules_check_resolution(
        .ambiguous,
        1,
        at(7, 1),
        &module_diagnostic,
    ));
    try testing.expectEqual(@as(u32, 1), module_diagnostic.module_index);
    try testing.expectEqualStrings(
        module_linker.ambiguous_export_message,
        module_diagnostic.diagnostic.message,
    );
}

//
// Checks that __link_modules_exports lists each module's namespace names sorted, with the
// ambiguous name and the starred `default` left out and the namespace export marked as one.
//
test "__link_modules_exports lists each module's resolvable names in order" {
    const inputs = resolve_inputs();
    var link = empty_link();
    defer module_linker.free_module_link(testing.allocator, &link);
    try module_linker.__link_modules_bases(testing.allocator, &inputs, &link);

    var state: module_linker.ResolveState = .{
        .modules = &inputs,
        .resolve_set = .empty,
    };
    defer state.resolve_set.deinit(testing.allocator);
    try module_linker.__link_modules_exports(testing.allocator, &state, &link);

    try testing.expectEqualSlices(u32, &.{ 0, 6, 10, 12 }, link.export_starts);
    const first = module_linker.module_exports(&link, 0);
    const expected = [_][]const u8{ "ns", "s", "t", "x", "y", "z" };
    try testing.expectEqual(expected.len, first.len);
    for (expected, first) |want, got| {
        try testing.expectEqualStrings(want, got.name);
    }
    try testing.expectEqual(module_linker.ExportKind.namespace, first[0].kind);
    try testing.expectEqual(module_linker.ExportKind.binding, first[3].kind);
    try testing.expectEqual(module_linker.program_global(&link, 0, 2), first[3].global);
    try testing.expectEqualStrings("default", module_linker.module_exports(&link, 1)[0].name);
}

//
// Checks link_modules refuses a source phase import of any module, at its binding, before the
// names the module imports.
//
test "link_modules refuses a source phase import before any name" {
    const source_import: lower_module.ImportBinding = .{
        .request = 0,
        .import_name = null,
        .location = at(3, 15),
        .is_source_phase = true,
    };
    const modules = [_]LoweredModule{
        lowered(.{
            .global_count = 3,
            .import_bindings = &.{ import_named(0, "missing", 2), source_import },
            .requested_modules = &.{request("./b.js")},
        }),
        lowered(.{}),
    };
    var link: ModuleLink = undefined;
    var module_diagnostic: ModuleDiagnostic = undefined;
    try testing.expectError(
        error.InvalidProgram,
        link_all(&modules, &.{ &.{1}, &.{} }, &link, &module_diagnostic),
    );
    try testing.expectEqual(@as(u32, 0), module_diagnostic.module_index);
    try testing.expectEqual(@as(u64, 3), module_diagnostic.diagnostic.location.line);
    try testing.expectEqual(@as(u64, 15), module_diagnostic.diagnostic.location.column);
    try testing.expectEqualStrings(
        module_linker.source_phase_message,
        module_diagnostic.diagnostic.message,
    );
}

//
// Checks find_link_errors gives each module its own first link error, goes on past a module that
// fails, and gives null to a module whose names all resolve.
//
test "find_link_errors gives each module its first link error" {
    const modules = [_]LoweredModule{
        lowered(.{
            .global_count = 2,
            .import_bindings = &.{import_named(0, "present", 4)},
            .requested_modules = &.{request("./b.js")},
        }),
        lowered(.{
            .global_count = 2,
            .local_exports = &.{export_local("present", 1)},
        }),
        lowered(.{
            .global_count = 3,
            .import_bindings = &.{ import_named(0, "missing", 5), import_named(0, "other", 6) },
            .requested_modules = &.{request("./b.js")},
        }),
        lowered(.{
            .global_count = 1,
            .indirect_exports = &.{export_from("gone", 0, "nothing", 8)},
            .requested_modules = &.{request("./b.js")},
        }),
    };
    var inputs: [4]ModuleInput = undefined;
    const requests = [_][]const u32{ &.{1}, &.{}, &.{1}, &.{1} };
    for (&modules, requests, 0..) |*module, request_modules, index| {
        inputs[index] = .{
            .lowered = module,
            .request_modules = request_modules,
        };
    }
    var link_errors: [4]?diagnostic_module.Diagnostic = undefined;
    try module_linker.find_link_errors(testing.allocator, &inputs, &link_errors);
    try testing.expect(link_errors[0] == null);
    try testing.expect(link_errors[1] == null);
    try testing.expectEqual(@as(u64, 5), link_errors[2].?.location.line);
    try testing.expectEqualStrings(module_linker.missing_export_message, link_errors[2].?.message);
    try testing.expectEqual(@as(u64, 8), link_errors[3].?.location.line);
    try testing.expectEqualStrings(module_linker.missing_export_message, link_errors[3].?.message);
    try testing.checkAllAllocationFailures(testing.allocator, find_and_drop, .{inputs[0..]});
}

//
// Calls find_link_errors on `inputs` with the allocator checkAllAllocationFailures gives.
//
fn find_and_drop(gpa: Allocator, inputs: []const ModuleInput) !void {
    var link_errors: [4]?diagnostic_module.Diagnostic = undefined;
    try module_linker.find_link_errors(gpa, inputs, link_errors[0..inputs.len]);
}
