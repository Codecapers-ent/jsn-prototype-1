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
