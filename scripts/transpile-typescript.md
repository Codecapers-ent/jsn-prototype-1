# transpile-typescript.mjs

Writes the JavaScript that the TypeScript compiler makes from a TypeScript file, with `transpileModule` and the options [check-compat-typescript.sh](check-compat-typescript.md) uses: ES2022 and ES modules. The smoke tests of the TypeScript features that emit code, such as [test-typescript-enums.sh](test-typescript-enums.md), run its output with node as the reference, since node v26 runs a `.ts` file only by erasing its types and refuses enums, namespaces, parameter properties and auto-accessors. [smoke-test-lib.sh](smoke-test-lib.md) runs it when `smoke_test_node_runs_transpiled` is 1.

```sh
scripts/install-typescript.sh
node scripts/transpile-typescript.mjs examples/typescript/enums/numeric-enums.ts /tmp/out.mjs tmp/node-tools
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<file>` | Yes | The TypeScript file to read. |
| `<output>` | Yes | The file to write the JavaScript to. A `.mjs` name makes node load it as an ES module. |
| `<typescript-directory>` | Yes | The directory whose `node_modules` holds TypeScript, where [install-typescript.sh](install-typescript.md) puts it. |

It exits with code 2 and prints its usage when an argument is missing, and with node's code for an uncaught error when it cannot load TypeScript or read or write a file. It does not check the types, so it writes JavaScript for a file with type errors too.
