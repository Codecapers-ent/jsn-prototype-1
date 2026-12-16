# test-typescript-index-signatures.sh

A smoke test of TypeScript's index signatures in classes, interfaces and object types. It runs each `.ts` file in `examples/typescript/index-signatures` and its subfolders with node v26, which erases the types itself, compiles it with the given compiler and runs the executable. Node and the executable both run from the file's folder. The executable must give exactly node's standard output, standard error, order of lines with both streams in one file, and exit codes, also when every write to standard output fails.

The examples cover index signatures in a class, also after `static` and `readonly`, in an interface and in an object type, beside a computed method name in a class. jsn erases each index signature. In a class, `[` followed by a name and `:` starts an index signature, and anything else in the brackets is a computed name, which jsn keeps.

```sh
zig build
scripts/test-typescript-index-signatures.sh zig-out/bin/jsn
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to test. |

It sets `smoke_test_find_arguments` to pick the `.ts` files and uses `run_example_folder_smoke_tests` from the shared steps in [smoke-test-lib.sh](smoke-test-lib.md), which need node v26 first on the PATH. It prints `PASS` or `FAIL` for each example, with a diff of each difference from node, and goes on after a failure. It exits with code 0 and prints `PASS` when every example behaves exactly like node, and exits with code 1 and prints `FAIL` with the number of failed examples otherwise. [examples/typescript/README.md](../examples/typescript/README.md) says how to add an example. [test-smoke.sh](test-smoke.md) runs every smoke test at once.
