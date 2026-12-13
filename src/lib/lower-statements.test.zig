//
// Tests lower-statements.zig. The tests here lower whole small programs, the kinds every user
// writes first, and check that each lowers to valid IR making the runtime calls ECMA-262's
// evaluation order asks for.
//

const std = @import("std");
const fixture_module = @import("lower-fixture.test.zig");

const expect_calls_in_order = fixture_module.expect_calls_in_order;
const expect_no_call = fixture_module.expect_no_call;

test "a hello world program writes its constant string with jsn_console_log_string" {
    const source = "console.log(\"hello\");\n";
    try expect_calls_in_order(source, &.{ "jsn_module_namespace", "jsn_console_log_string" });
    try expect_no_call(source, "jsn_call");
    try expect_no_call(source, "jsn_get_global");
}

test "a for loop compares, adds and increments before console.log is called" {
    try expect_calls_in_order(
        "let total = 0;\nfor (let i = 0; i < 3; i++) { total += i; }\nconsole.log(total);\n",
        &.{ "jsn_less", "jsn_add", "jsn_to_numeric", "jsn_increment", "jsn_get_global", "jsn_call" },
    );
}

test "try, catch and finally throw, catch the completion and run the finally block" {
    try expect_calls_in_order(
        "try { throw new Error(\"x\"); } catch (error) { console.log(error.message); }" ++
            " finally { console.log(\"done\"); }\n",
        &.{
            "jsn_construct",        "jsn_throw",              "jsn_catch",
            "jsn_get_property",     "jsn_call",               "jsn_catch_completion",
            "jsn_console_log_string", "jsn_rethrow",
        },
    );
}

test "a closure gets an environment its arrow function reads" {
    try expect_calls_in_order(
        "function make(n) { return () => n + 1; }\nconsole.log(make(1)());\n",
        &.{
            "jsn_function_create", "jsn_environment_create", "jsn_function_create",
            "jsn_function_environment", "jsn_add", "jsn_call", "jsn_call",
        },
    );
}

test "object and array literals destructure through properties and an iterator" {
    try expect_calls_in_order(
        "const point = { x: 1, y: [2, 3] };\nconst { x, y: [a, ...rest] } = point;\n" ++
            "console.log(x, a, rest);\n",
        &.{
            "jsn_object_create",       "jsn_define_data_property", "jsn_array_create",
            "jsn_array_append",        "jsn_define_data_property", "jsn_require_object_coercible",
            "jsn_get_property",        "jsn_get_iterator",         "jsn_iterator_step",
            "jsn_iterator_close",      "jsn_call",
        },
    );
}

test "classes with private names, accessors, statics and super lower to class calls" {
    try expect_calls_in_order(
        "class Animal { #name; constructor(name) { this.#name = name; }" ++
            " get name() { return this.#name; } static make() { return new Animal(\"a\"); } }\n" ++
            "class Dog extends Animal { speak() { return super.name + \"!\"; } }\n" ++
            "console.log(new Dog(\"d\").speak());\n",
        &.{
            "jsn_private_name_create", "jsn_class_create",    "jsn_define_method",
            "jsn_class_set_field_initializer", "jsn_class_create", "jsn_construct",
            "jsn_private_set",         "jsn_private_get",     "jsn_private_define",
            "jsn_get_super_property",
        },
    );
}

test "while, do-while, switch and a labelled for-in lower without other calls" {
    try expect_calls_in_order(
        "while (true) { break; }\ndo { } while (false);\n" ++
            "switch (1) { case 1: console.log(1); break; default: console.log(2); }\n" ++
            "outer: for (const k in {a: 1}) { continue outer; }\n",
        &.{ "jsn_strict_equal", "jsn_call", "jsn_call", "jsn_for_in_create", "jsn_for_in_step" },
    );
}
