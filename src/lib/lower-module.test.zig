//
// Tests lower-module.zig: lowers small modules with imports and exports and checks that imported
// bindings are read live, through a check for an uninitialized binding, as ECMA-262's module
// environments ask.
//

const fixture_module = @import("lower-fixture.test.zig");

const expect_calls_in_order = fixture_module.expect_calls_in_order;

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
