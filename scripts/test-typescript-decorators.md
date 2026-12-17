# test-typescript-decorators.sh

A smoke test of decorators, `@name` before a class and its elements, as TC39's decorators proposal and TypeScript have them. It compiles each `.ts` file in `examples/typescript/decorators` and its subfolders with the given compiler and runs the executable, and runs the JavaScript that the TypeScript compiler's `transpileModule` makes from the file, to ES2022, with node v26, through [transpile-typescript.mjs](../scripts/transpile-typescript.mjs). Node v26 runs a `.ts` file itself only by erasing its types, and refuses decorators, which emit code. Node and the executable both run from the file's folder. The executable must give exactly node's standard output, standard error, order of lines with both streams in one file, and exit codes, also when every write to standard output fails.

The examples cover a class decorator that replaces the class and one that adds an initializer, method, getter, setter, field and accessor decorators on public, private and static elements, a decorator factory, decorators reached through members and in parentheses, the order decorators are evaluated and applied in, each decorator's context and the `access` it gives to a private element, initializers that `context.addInitializer` adds, and the error when one is added too late. jsn turns a decorated class into a `let` that evaluates the decorators and a class whose first static block decorates it through the built-in module `node:internal/typescript-decorators`, as [typescript-decorators.md](../docs/typescript-decorators.md) explains.

```sh
zig build
scripts/install-typescript.sh
scripts/test-typescript-decorators.sh zig-out/bin/jsn
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to test. |

It sets `smoke_test_find_arguments` to pick the `.ts` files, calls `smoke_test_require_typescript`, which needs TypeScript in `tmp/node-tools` where [install-typescript.sh](install-typescript.md) puts it, and uses `run_example_folder_smoke_tests` from the shared steps in [smoke-test-lib.sh](smoke-test-lib.md), which need node v26 first on the PATH. It prints `PASS` or `FAIL` for each example, with a diff of each difference from node, and goes on after a failure. It exits with code 0 and prints `PASS` when every example behaves exactly like node, and exits with code 1 and prints `FAIL` with the number of failed examples otherwise. [examples/typescript/README.md](../examples/typescript/README.md) says how to add an example. [test-smoke.sh](test-smoke.md) runs every smoke test at once.
