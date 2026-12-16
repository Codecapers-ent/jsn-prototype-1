# test-typescript-type-arguments.sh

A smoke test of TypeScript's type arguments in expressions. It runs each `.ts` file in `examples/typescript/type-arguments` and its subfolders with node v26, which erases the types itself, compiles it with the given compiler and runs the executable. Node and the executable both run from the file's folder. The executable must give exactly node's standard output, standard error, order of lines with both streams in one file, and exit codes, also when every write to standard output fails.

The examples cover type arguments in calls, in `new` expressions with and without arguments, in method calls, in tagged templates and in optional calls, nested ones that end in `>>` or `>>>`, function and object types as type arguments, instantiation expressions, which give a function or a class type arguments without calling it, and generic async arrow functions, beside comparisons with `<` and `>` that must stay comparisons. jsn reads each one with its TypeScript parser, which looks ahead from a `<` to decide whether it starts type arguments, and erases them.

```sh
zig build
scripts/test-typescript-type-arguments.sh zig-out/bin/jsn
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to test. |

It sets `smoke_test_find_arguments` to pick the `.ts` files and uses `run_example_folder_smoke_tests` from the shared steps in [smoke-test-lib.sh](smoke-test-lib.md), which need node v26 first on the PATH. It prints `PASS` or `FAIL` for each example, with a diff of each difference from node, and goes on after a failure. It exits with code 0 and prints `PASS` when every example behaves exactly like node, and exits with code 1 and prints `FAIL` with the number of failed examples otherwise. [examples/typescript/README.md](../examples/typescript/README.md) says how to add an example. [test-smoke.sh](test-smoke.md) runs every smoke test at once.
