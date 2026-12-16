# test-typescript-auto-accessors.sh

A smoke test of TypeScript's auto-accessors, class members declared with `accessor`. It compiles each `.ts` file in `examples/typescript/auto-accessors` and its subfolders with the given compiler and runs the executable, and runs the JavaScript that the TypeScript compiler's `transpileModule` makes from the file, to ES2022, with node v26, through [transpile-typescript.mjs](../scripts/transpile-typescript.mjs). Node v26 runs a `.ts` file itself only by erasing its types, and refuses auto-accessors, which emit code. Node and the executable both run from the file's folder. The executable must give exactly node's standard output, standard error, order of lines with both streams in one file, and exit codes, also when every write to standard output fails.

The examples cover instance and static auto-accessors, with and without an initializer, with a private name, a string name, a number name and a computed literal name, beside a private field with the name jsn would pick for the storage, an `abstract` one, which is erased, a subclass that replaces the getter and the setter, and a static one reached through a subclass and in a named class expression. jsn turns each into a private field that holds the value and a getter and a setter that read and write it, as the TypeScript compiler emits it.

```sh
zig build
scripts/install-typescript.sh
scripts/test-typescript-auto-accessors.sh zig-out/bin/jsn
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to test. |

It sets `smoke_test_find_arguments` to pick the `.ts` files, calls `smoke_test_require_typescript`, which needs TypeScript in `tmp/node-tools` where [install-typescript.sh](install-typescript.md) puts it, and uses `run_example_folder_smoke_tests` from the shared steps in [smoke-test-lib.sh](smoke-test-lib.md), which need node v26 first on the PATH. It prints `PASS` or `FAIL` for each example, with a diff of each difference from node, and goes on after a failure. It exits with code 0 and prints `PASS` when every example behaves exactly like node, and exits with code 1 and prints `FAIL` with the number of failed examples otherwise. [examples/typescript/README.md](../examples/typescript/README.md) says how to add an example. [test-smoke.sh](test-smoke.md) runs every smoke test at once.
