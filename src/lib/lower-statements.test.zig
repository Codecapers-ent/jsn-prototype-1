//
// Tests lower-statements.zig. The tests here lower whole small programs, the kinds every user
// writes first, and check that each lowers to valid IR making the runtime calls ECMA-262's
// evaluation order asks for.
//

const std = @import("std");
const fixture_module = @import("lower-fixture.test.zig");

const expect_calls_in_order = fixture_module.expect_calls_in_order;
const check_allocation_failures = fixture_module.check_allocation_failures;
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

test "labelled blocks, switch, try with break and continue through finally" {
    const source = "let x = 1;\nl: { if (x) break l; x++; }\n" ++
        "switch (x) { case 1: { let y = 2; console.log(y); } case 2: break; default: x = 3; }\n" ++
        "outer: for (let i = 0; i < 3; i++) { try { if (i) continue outer; break; } catch { } " ++
        "finally { x++; } }\n" ++
        "function f() { try { return 1; } finally { console.log(2); } }\n" ++
        "function g() { for (const v of [1]) { try { return v; } finally { x--; } } }\n" ++
        "try { throw 1; } catch (e) { x = e; }\ntry { x++; } catch ({ message }) { }\n" ++
        "console.log(f(), g(), x);\n";
    try check_allocation_failures(source);
}

test "declarations without initializers, classes and functions in blocks" {
    const source = "var a; let b; { class K {} function h() {} let c; console.log(K, h, c); }\n" ++
        "for (let i = 0; i < 1; i++) { setTimeout(() => i); }\nfor (var j in {}) ;\n" ++
        "do { a = 1; } while (!a);\nif (a) ; else ;\nconsole.log(a, b);\n";
    try check_allocation_failures(source);
}

test "bare returns, labels that do not match, continue past a switch and repeated finally exits" {
    const source = "function r() { return; }\nlet x = 0, i;\n" ++
        "a: for (;;) { b: { break a; } }\n" ++
        "for (;;) { switch (x) { case 0: x++; continue; default: } break; }\n" ++
        "for (;;) { try { if (x) break; break; } finally { x++; } }\n" ++
        "for (i = 0; i < 1; i++) ;\n" ++
        "let f;\nswitch (x) { case 1: let y = 1; f = () => y; break; default: function sw() {} " ++
        "}\n" ++
        "function cap(p) { let q = 1; { let z = 2; } return () => p + q; }\n" ++
        "function dflt(a = 1) { var b = 2; return () => a + b; }\n" ++
        "console.log(r(), f, cap(1), dflt());\n";
    try check_allocation_failures(source);
}

test "a closure whose own scope is captured takes its closure environment as parent" {
    const source = "function outer() { let v = 1; function inner(p) { return () => v + p; } " ++
        "return inner; }\n" ++
        "console.log(outer()(2)());\n";
    try expect_calls_in_order(source, &.{ "jsn_function_environment", "jsn_environment_create" });
    try check_allocation_failures(source);
}

test "a `using` declaration makes a stack, adds its value and disposes it at the block's end" {
    const source = "{ console.log(0); using a = b, c = null; console.log(a); }\n";
    try expect_calls_in_order(source, &.{
        "jsn_call",           "jsn_using_stack",       "jsn_get_global",
        "jsn_using_add",      "jsn_using_add",         "jsn_get_global",
        "jsn_call",           "jsn_catch_completion",  "jsn_using_dispose",
    });
    try check_allocation_failures(source);
}

test "an `await using` declaration awaits its disposal in functions and at the top level" {
    const in_function = "async function f() { await using a = b; return a; }\nf();\n";
    try expect_calls_in_order(
        in_function,
        &.{ "jsn_using_stack", "jsn_using_add", "jsn_using_dispose", "jsn_await" },
    );
    try check_allocation_failures(in_function);
    const top_level = "await using a = b;\nusing c = d;\nconsole.log(a, c);\n";
    try expect_calls_in_order(
        top_level,
        &.{ "jsn_using_stack", "jsn_using_add", "jsn_using_add", "jsn_using_dispose" },
    );
    try check_allocation_failures(top_level);
}

test "a `using` declaration disposes on break, continue, return and a thrown error" {
    const source = "function g(x) { for (;;) { using a = x; if (a) break; if (!a) continue; " ++
        "return a; } }\n" ++
        "function h() { using a = null; throw new Error(\"e\"); }\n" ++
        "function* k() { using a = null; yield 1; }\n" ++
        "console.log(g(1), h, k);\n";
    try expect_calls_in_order(source, &.{ "jsn_using_stack", "jsn_using_add", "jsn_using_dispose" });
    try expect_no_call("{ let a = 1; console.log(a); }\n", "jsn_using_stack");
    try check_allocation_failures(source);
}

test "an async generator's return of a value awaits it there, and a bare return awaits nothing" {
    try expect_calls_in_order(
        "async function* g() { try { return f(); } catch (e) {} }\nclass C { async *m() { return 1; } }\n",
        &.{ "jsn_call", "jsn_await", "jsn_await" },
    );
    try expect_no_call("async function* g() { return; }\nasync function* h() {}\n", "jsn_await");
    try expect_no_call("function* g() { return 1; }\nasync function h() { return 1; }\n", "jsn_await");
    try check_allocation_failures("async function* g() { return 1; }\ng().next();\n");
}

test "a `using` declaration in a for head disposes at the loop's end, and in a for-of head each turn" {
    try expect_calls_in_order(
        "for (using a = b, c = d; a; ) { break; }\n",
        &.{ "jsn_using_stack", "jsn_using_add", "jsn_using_add", "jsn_catch_completion", "jsn_using_dispose" },
    );
    try expect_calls_in_order(
        "for (using a of b) { console.log(a); }\n",
        &.{ "jsn_get_iterator", "jsn_iterator_step", "jsn_using_stack", "jsn_using_add", "jsn_using_dispose" },
    );
    try expect_calls_in_order(
        "async function f() { for (await using a of b) {} for await (using c of d) {} }\nf();\n",
        &.{ "jsn_using_stack", "jsn_using_add", "jsn_using_dispose", "jsn_await" },
    );
    try check_allocation_failures("for (using a = b; ; ) break;\nfor (using c of d) continue;\nouter: for (using e of f) { for (;;) continue outer; }\n");
}
