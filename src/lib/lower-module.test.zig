//
// Tests lower-module.zig: lowers small modules with imports and exports and checks that imported
// bindings are read live, through a check for an uninitialized binding, as ECMA-262's module
// environments ask.
//

const fixture_module = @import("lower-fixture.test.zig");

const expect_calls_in_order = fixture_module.expect_calls_in_order;
const check_allocation_failures = fixture_module.check_allocation_failures;

test "named and namespace imports are read through a check for an uninitialized binding" {
    try expect_calls_in_order(
        "import { a as b } from \"./a.js\";\nimport * as ns from \"./b.js\";\n" ++
            "console.log(b, ns);\nexport { b as c };\nexport * from \"./c.js\";\n",
        &.{
            "jsn_module_namespace", "jsn_get_global", "jsn_throw_uninitialized",
            "jsn_throw_uninitialized", "jsn_call",
        },
    );
}

test "a default import is checked before it is called" {
    try expect_calls_in_order(
        "import d from \"./d.js\";\nd();\n",
        &.{ "jsn_module_namespace", "jsn_throw_uninitialized", "jsn_call" },
    );
}

test "re-exports, string export names and exports of every declaration kind" {
    const source = "import { a as b } from \"./a.js\";\nexport { b };\nexport * from " ++
        "\"./c.js\";\n" ++
        "export * as ns from \"./d.js\";\nexport { x as y, z as \"s t\" } from \"./e.js\";\n" ++
        "const q = 1;\nexport { q as \"q-str\" };\nexport class K {}\nexport function fn() {}\n" ++
        "export const { m, n: [p, ...r], ...rest } = { m: 1, n: [2] };\nexport let [w = 1] = " ++
        "[];\n" ++
        "export var v;\nexport default class {}\n";
    try check_allocation_failures(source);
}

test "an anonymous default export function and an expression default" {
    try check_allocation_failures("export default function () {}\n");
    try check_allocation_failures("export default 1 + 2;\n");
    try check_allocation_failures("export default async function* () {}\n");
}

test "a named default class export" {
    try check_allocation_failures("export default class Named { static x = Named; }\n");
}

test "a named default function export binds its own name" {
    try check_allocation_failures("export default function named() { return named; }\n");
}

//
// Checks a lowered module keeps the mask of the modules that define the globals its code reads,
// writes or takes the typeof of, that a binding of the same name is no global, and that
// globalThis needs every such module.
//
test "a lowered module notes the modules that define the globals it names" {
    const std = @import("std");
    const lower_module = @import("lower-module.zig");
    const node_modules = @import("node-modules.zig");
    const gpa = std.testing.allocator;
    const cases = [_]struct { source: []const u8, mask: u64 }{
        .{
            .source = "new AbortController();\ntypeof TextEncoder;\natob = 1;\nconsole.log(1);\n",
            .mask = node_modules.global_module_mask("AbortSignal") |
                node_modules.global_module_mask("TextDecoder") |
                node_modules.global_module_mask("atob"),
        },
        .{ .source = "const EventTarget = 1;\nEventTarget;\n", .mask = 0 },
        .{ .source = "globalThis.Event;\n", .mask = node_modules.all_globals_mask },
        .{ .source = "process.stdin;\n", .mask = node_modules.global_module_mask("process") | node_modules.standard_input_mask },
        .{ .source = "const { stdin } = process;\n", .mask = node_modules.global_module_mask("process") | node_modules.standard_input_mask },
        .{ .source = "import { stdin } from \"node:process\";\nstdin;\n", .mask = node_modules.standard_input_mask },
        .{ .source = "let name = \"\";\nname += process.argv[0];\nprocess[name];\n", .mask = node_modules.global_module_mask("process") | node_modules.standard_input_mask },
        .{ .source = "process.stdout;\n", .mask = node_modules.global_module_mask("process") },
    };
    for (cases) |case| {
        var lowered: lower_module.LoweredModule = undefined;
        try fixture_module.lower_source(gpa, case.source, &lowered);
        defer lower_module.free_lowered_module(gpa, &lowered);
        try std.testing.expectEqual(case.mask, lowered.global_modules);
    }
}

//
// Checks a source phase import, `import source a from "m"`, becomes a static request and an
// import binding marked as one, with no name, which the module linker refuses, while an ordinary
// default import keeps the name `default`.
//
test "a source phase import becomes a marked import binding of a static request" {
    const std = @import("std");
    const lower_module = @import("lower-module.zig");
    const gpa = std.testing.allocator;
    var lowered: lower_module.LoweredModule = undefined;
    try fixture_module.lower_source(
        gpa,
        "import source a from \"./a.js\";\nimport b from \"./b.js\";\n",
        &lowered,
    );
    defer lower_module.free_lowered_module(gpa, &lowered);
    try std.testing.expectEqual(@as(usize, 2), lowered.import_bindings.len);
    const source_binding = lowered.import_bindings[0];
    try std.testing.expect(source_binding.is_source_phase);
    try std.testing.expect(source_binding.import_name == null);
    try std.testing.expectEqual(@as(u64, 1), source_binding.location.line);
    try std.testing.expectEqual(@as(u64, 15), source_binding.location.column);
    try std.testing.expect(lowered.requested_modules[source_binding.request].is_static);
    try std.testing.expectEqualStrings(
        "./a.js",
        lowered.requested_modules[source_binding.request].specifier,
    );
    try std.testing.expect(!lowered.import_bindings[1].is_source_phase);
    try std.testing.expectEqualStrings("default", lowered.import_bindings[1].import_name.?);
    try check_allocation_failures("import source a from \"./a.js\";\n");
}

//
// Checks a module is plain console output only when every item is a call of a plain console
// method with literals and no `%`, or a directive, so the linker leaves out the primitives'
// prototypes and %j's JSON only where no lookup on a primitive or format string can happen.
//
test "a module is plain console output only when it can look nothing up on a primitive" {
    const std = @import("std");
    const lower_module = @import("lower-module.zig");
    const gpa = std.testing.allocator;
    const cases = [_]struct { source: []const u8, plain: bool }{
        .{ .source = "console.log(\"Hello, world!\");\n", .plain = true },
        .{ .source = "\"use strict\";\nconsole.error(1, true, null);\nconsole.info();\n", .plain = true },
        .{ .source = "console.log(\"%j\", 1);\n", .plain = false },
        .{ .source = "console.log(\"\\x25j\", 1);\n", .plain = false },
        .{ .source = "console.log(\"a\".length);\n", .plain = false },
        .{ .source = "console.log(-1);\n", .plain = false },
        .{ .source = "console.trace(\"x\");\n", .plain = false },
        .{ .source = "console[\"log\"](\"x\");\n", .plain = false },
        .{ .source = "console?.log(\"x\");\n", .plain = false },
        .{ .source = "const console = { log() {} };\nconsole.log(\"x\");\n", .plain = false },
        .{ .source = "const x = \"a\";\nconsole.log(x);\n", .plain = false },
        .{ .source = "console.log(`a`);\n", .plain = false },
        .{ .source = "import \"./a.js\";\nconsole.log(\"x\");\n", .plain = false },
        // The CommonJS wrapper of a plain module, and of one that requires a module.
        .{ .source = "import __jsn_loader from \"node:internal/commonjs\"; const __jsn_module = __jsn_loader(import.meta, (__jsn_specifier) => { return -2; }, function (exports, require, module, __filename, __dirname) {\nconsole.log(\"x\");\n});\nconst __jsn_exports = __jsn_loader.finish(__jsn_module);\nexport { __jsn_exports as default, __jsn_exports as \"module.exports\" };\n", .plain = true },
        .{ .source = "import __jsn_loader from \"node:internal/commonjs\"; const __jsn_module = __jsn_loader(import.meta, (__jsn_specifier) => { switch (__jsn_specifier) { case \"./a.js\": return 1; } return -2; }, function (exports, require, module, __filename, __dirname) {\nconsole.log(\"x\");\n});\nconst __jsn_exports = __jsn_loader.finish(__jsn_module);\nexport { __jsn_exports as default, __jsn_exports as \"module.exports\" };\n", .plain = false },
    };
    for (cases) |case| {
        var lowered: lower_module.LoweredModule = undefined;
        try fixture_module.lower_source(gpa, case.source, &lowered);
        defer lower_module.free_lowered_module(gpa, &lowered);
        std.testing.expectEqual(case.plain, lowered.plain_console_output) catch |err| {
            std.debug.print("source: {s}\n", .{case.source});
            return err;
        };
    }
}
