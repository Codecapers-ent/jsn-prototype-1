# test-typescript-advanced-types.sh

A smoke test of TypeScript's conditional types with `infer`, mapped types, template literal types, `unique symbol` and computed names in object types. It runs each `.ts` file in `examples/typescript/advanced-types` and its subfolders with node v26, which erases the types itself, compiles it with the given compiler and runs the executable. Node and the executable both run from the file's folder. The executable must give exactly node's standard output, standard error, order of lines with both streams in one file, and exit codes, also when every write to standard output fails.

The examples cover conditional types, also nested in the false branch and in brackets after `extends`, `infer` with and without a constraint, also as the checked type of a conditional type in brackets after `extends`, as in `T extends (infer U extends number ? 1 : 0) ? A : B`, where the `?` after the constraint starts the inner conditional type, mapped types with `readonly`, `?`, their `+` and `-` forms and keys renamed with `as`, template literal types, `unique symbol`, and `[Symbol.iterator]` as the name of a method in an object type. jsn erases each type. A type whose `extends` is followed by `?` on the same line is a conditional type, and the type after its `extends` cannot be one itself unless it is in brackets, as in TypeScript.

```sh
zig build
scripts/test-typescript-advanced-types.sh zig-out/bin/jsn
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to test. |

It sets `smoke_test_find_arguments` to pick the `.ts` files and uses `run_example_folder_smoke_tests` from the shared steps in [smoke-test-lib.sh](smoke-test-lib.md), which need node v26 first on the PATH. It prints `PASS` or `FAIL` for each example, with a diff of each difference from node, and goes on after a failure. It exits with code 0 and prints `PASS` when every example behaves exactly like node, and exits with code 1 and prints `FAIL` with the number of failed examples otherwise. [examples/typescript/README.md](../examples/typescript/README.md) says how to add an example. [test-smoke.sh](test-smoke.md) runs every smoke test at once.
