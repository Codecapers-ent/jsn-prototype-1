# test-typescript-type-assertions.sh

A smoke test of TypeScript's type assertions. It runs each `.ts` file in `examples/typescript/type-assertions` and its subfolders with node v26, which erases the types itself, compiles it with the given compiler and runs the executable. Node and the executable both run from the file's folder. The executable must give exactly node's standard output, standard error, order of lines with both streams in one file, and exit codes, also when every write to standard output fails.

The examples cover `as` with a type, `as const`, `satisfies`, an assertion through `unknown`, an assertion as the target of an assignment and the non-null assertion `!` after names, calls and member expressions, also before a compound assignment. jsn erases each assertion and keeps the expression before it, so a `!` on the next line still starts a new statement, as in node. An example cannot use the older `<T>value` form, since node refuses it when it erases types, so unit tests cover that form.

```sh
zig build
scripts/test-typescript-type-assertions.sh zig-out/bin/jsn
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to test. |

It sets `smoke_test_find_arguments` to pick the `.ts` files and uses `run_example_folder_smoke_tests` from the shared steps in [smoke-test-lib.sh](smoke-test-lib.md), which need node v26 first on the PATH. It prints `PASS` or `FAIL` for each example, with a diff of each difference from node, and goes on after a failure. It exits with code 0 and prints `PASS` when every example behaves exactly like node, and exits with code 1 and prints `FAIL` with the number of failed examples otherwise. [examples/typescript/README.md](../examples/typescript/README.md) says how to add an example. [test-smoke.sh](test-smoke.md) runs every smoke test at once.
