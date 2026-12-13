//
// Tests lower-functions.zig: generators, async functions, async generators, parameters with
// defaults and a rest, `arguments`, spread calls and top-level await, each lowered as a whole
// program to valid IR making the runtime calls in ECMA-262's order.
//

const fixture_module = @import("lower-fixture.test.zig");

const expect_calls_in_order = fixture_module.expect_calls_in_order;

test "a generator yields and delegates, and for-of steps and closes its iterator" {
    try expect_calls_in_order(
        "function* g() { yield 1; yield* [2]; }\nfor (const v of g()) console.log(v);\n",
        &.{
            "jsn_function_create", "jsn_yield",          "jsn_yield_delegate", "jsn_call",
            "jsn_get_iterator",    "jsn_iterator_step",  "jsn_call",           "jsn_iterator_close",
        },
    );
}

test "an async function and top-level await both await through jsn_await" {
    try expect_calls_in_order(
        "async function f() { await 1; }\nawait f();\n",
        &.{ "jsn_function_create", "jsn_await", "jsn_call", "jsn_await" },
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
