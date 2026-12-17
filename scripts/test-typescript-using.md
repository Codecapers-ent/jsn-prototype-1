# test-typescript-using.sh

A smoke test of `using` and `await using` declarations, ECMAScript's explicit resource management, which TypeScript reads with a type annotation on each name. It runs each `.ts` file in `examples/typescript/using` and its subfolders with node v26, which erases the types itself and runs the declarations, compiles it with the given compiler and runs the executable. Node and the executable both run from the file's folder. The executable must give exactly node's standard output, standard error, order of lines with both streams in one file, and exit codes, also when every write to standard output fails.

The examples cover `using` in blocks, functions, loops left by `break` and `continue`, and generators closed early, with type annotations, null and undefined values and `using` used as a name; the TypeError for a value without `Symbol.dispose` and the SuppressedError that joins errors; and `await using` in an async function and at the top level of a module, with `Symbol.asyncDispose`, a `Symbol.dispose` fallback and a `using` value in the same block. jsn reads each declaration with its TypeScript parser and disposes of the values as [using-declarations.md](../docs/using-declarations.md) explains.

```sh
zig build
scripts/test-typescript-using.sh zig-out/bin/jsn
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to test. |

It sets `smoke_test_find_arguments` to pick the `.ts` files and uses `run_example_folder_smoke_tests` from the shared steps in [smoke-test-lib.sh](smoke-test-lib.md), which need node v26 first on the PATH. It prints `PASS` or `FAIL` for each example, with a diff of each difference from node, and goes on after a failure. It exits with code 0 and prints `PASS` when every example behaves exactly like node, and exits with code 1 and prints `FAIL` with the number of failed examples otherwise. [examples/typescript/README.md](../examples/typescript/README.md) says how to add an example. [test-smoke.sh](test-smoke.md) runs every smoke test at once.
