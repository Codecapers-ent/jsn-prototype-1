//
// Tests lower-expressions.zig: object literals with accessors, computed keys, templates,
// optional chains, ??, typeof of a global, void and delete, each lowered as a whole program.
//

const fixture_module = @import("lower-fixture.test.zig");

const expect_calls_in_order = fixture_module.expect_calls_in_order;
const expect_no_call = fixture_module.expect_no_call;

test "an object literal defines accessors, a computed template key and a method with super" {
    try expect_calls_in_order(
        "const o = { get v() { return 1; }, set v(x) {}, [`k${1}`]: o?.v ?? 2," ++
            " m() { return super.m; } };\n",
        &.{
            "jsn_object_create",        "jsn_define_accessor",   "jsn_define_accessor",
            "jsn_to_string",            "jsn_add",               "jsn_to_property_key",
            "jsn_throw_uninitialized",  "jsn_get_property",      "jsn_define_data_property",
            "jsn_define_data_property", "jsn_function_home_object", "jsn_get_super_property",
        },
    );
}

test "typeof of an unbound name reads the global without throwing, and delete removes a property" {
    const source = "let s = typeof x === 'undefined' ? void 0 : delete o.p;\n";
    try expect_calls_in_order(
        source,
        &.{ "jsn_typeof_global", "jsn_strict_equal", "jsn_get_global", "jsn_delete_property" },
    );
}

test "console.log of something other than one constant string makes an ordinary call" {
    try expect_calls_in_order("console.log(\"a\", \"b\");\n", &.{ "jsn_get_global", "jsn_call" });
    try expect_no_call("console.log(\"a\", \"b\");\n", "jsn_console_log_string");
    try expect_no_call("let console = 1;\nconsole.log(\"a\");\n", "jsn_console_log_string");
}
