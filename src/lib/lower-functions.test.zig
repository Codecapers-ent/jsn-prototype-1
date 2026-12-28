//
// Tests lower-functions.zig: generators, async functions, async generators, parameters with
// defaults and a rest, `arguments`, spread calls and top-level await, each lowered as a whole
// program to valid IR making the runtime calls in ECMA-262's order.
//

const fixture_module = @import("lower-fixture.test.zig");

const expect_calls_in_order = fixture_module.expect_calls_in_order;
const expect_no_call = fixture_module.expect_no_call;
const check_allocation_failures = fixture_module.check_allocation_failures;

test "a generator yields and delegates, and for-of steps and closes its iterator" {
    try expect_calls_in_order(
        "function* g() { yield 1; yield* [2]; }\nfor (const v of g()) console.log(v);\n",
        &.{
            "jsn_generator_function_create", "jsn_yield", "jsn_yield_delegate", "jsn_call",
            "jsn_get_iterator",    "jsn_iterator_step",  "jsn_call",           "jsn_iterator_close",
        },
    );
}

test "an async function awaits through jsn_await and top-level await through jsn_module_await" {
    try expect_calls_in_order(
        "async function f() { await 1; }\nawait f();\n",
        &.{ "jsn_async_function_create", "jsn_await", "jsn_call", "jsn_module_await" },
    );
}

test "parameters with a default and a rest make arguments and a rest array, and spread calls" {
    try expect_calls_in_order(
        "function h(a, b = a, ...rest) { return arguments.length + rest.length; }\nh(...[1, 2]);\n",
        &.{
            "jsn_arguments_create", "jsn_rest_array", "jsn_get_property", "jsn_get_property",
            "jsn_add",              "jsn_array_append_spread", "jsn_call_spread",
        },
    );
}

test "an async generator gets an async iterator for for-await and yields" {
    try expect_calls_in_order(
        "async function* ag() { for await (const x of []) yield x; }\n",
        &.{ "jsn_get_async_iterator", "jsn_iterator_step", "jsn_yield", "jsn_iterator_close" },
    );
}

test "an exported let reads through its TDZ check and updates in place" {
    try expect_calls_in_order(
        "export let count = 0;\nexport function bump() { count++; }\nexport default class {}\n",
        &.{
            "jsn_function_create", "jsn_throw_uninitialized", "jsn_to_numeric", "jsn_increment",
            "jsn_class_create",
        },
    );
}

test "object methods of every kind and computed accessor names" {
    const source = "let k = \"m\";\nlet o = { async *ag() {}, async am() {}, *gm() {}, get " ++
        "[k]() { return 1; },\n" ++
        "  set [k](v) {}, [k + 1]() {}, m() { return super.m; } };\nconsole.log(o);\n";
    try check_allocation_failures(source);
}

test "arrows capture this, new.target, arguments and the home object" {
    const source = "class A { m() { return 1; } }\nclass B extends A {\n" ++
        "  constructor() { const f = () => super(); f(); const g = () => new.target; g(); }\n" ++
        "  m() { const h = () => super.m() + this.x + arguments.length; return h(); }\n}\n" ++
        "function F() { return () => [this, new.target, arguments]; }\n" ++
        "const af = async () => 1; const ax = async x => x;\nconsole.log(new B().m(), F(), " ++
        "af(), ax(1));\n";
    try check_allocation_failures(source);
}

test "a derived constructor calls super with a spread and through an arrow" {
    const source = "class A {}\nclass B extends A { constructor(...a) { super(...a); } }\n" ++
        "class C extends A { constructor() { (() => super(1, 2))(); } }\nnew B(1); new C();\n";
    try check_allocation_failures(source);
}

test "parameters with patterns, defaults and duplicate-free closures" {
    const source = "function f(a, { b, c = 1 } = {}, [d, ...e] = [], ...r) { return () => a + " ++
        "b + c + d + e + r; }\n" ++
        "function g(x = () => x) { var x; return x; }\nconsole.log(f(1), g());\n";
    try check_allocation_failures(source);
}

test "a generator whose parameters are not simple ends its prologue at jsn_generator_start" {
    try expect_calls_in_order(
        "function* g(a = f()) { yield a; }\n",
        &.{ "jsn_call", "jsn_generator_start", "jsn_yield" },
    );
    try expect_calls_in_order(
        "async function* h([b]) { yield b; }\n",
        &.{ "jsn_get_iterator", "jsn_generator_start", "jsn_yield" },
    );
    try expect_calls_in_order(
        "class C { async *n(...d) { yield d; } }\nconst o = { *p(e = 1) { yield e; } };\n",
        &.{ "jsn_rest_array", "jsn_generator_start", "jsn_yield", "jsn_generator_start", "jsn_yield" },
    );
}

test "a generator with a simple parameter list, or a function that is no generator, has no jsn_generator_start" {
    try expect_no_call("function* g(a, b) { yield a + b; }\nasync function* h() {}\n", "jsn_generator_start");
    try expect_no_call("function f(a = 1) {}\nasync function af({ b }) {}\nconst k = (c = 2) => c;\n", "jsn_generator_start");
}

test "super() binds this before it runs the class's field initializers" {
    try expect_calls_in_order(
        "class A {}\nclass B extends A { x = 1; constructor() { super(); } }\nnew B();\n",
        &.{ "jsn_super_call", "jsn_throw_reference_error", "jsn_initialize_fields" },
    );
    try expect_calls_in_order(
        "class A {}\nclass B extends A { constructor(...a) { super(...a); } }\nnew B();\n",
        &.{ "jsn_super_call_spread", "jsn_throw_reference_error", "jsn_initialize_fields" },
    );
}
