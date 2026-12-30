# test-getting-started.sh

A smoke test of the getting started guides. It compiles each program in [examples/getting-started](../examples/getting-started/README.md) with the given compiler, runs it the way its guide does, and checks it behaves exactly like node v26 running the same program. It also checks that each guide in `docs/` shows the code of its example as it is, so what a reader copies is what the test runs.

```sh
zig build
scripts/install-typescript.sh
scripts/test-getting-started.sh zig-out/bin/jsn
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to test. |

- **The guides' code.** [check-guide-code.mjs](check-guide-code.md) looks for each file among the guide's code blocks.
- **Programs that end** are compared as every other example is, with `smoke_test_compare_with_node` from [smoke-test-lib.sh](smoke-test-lib.md), which gives them their guide's arguments and runs them in their guide's folder. node refuses the TypeScript guide's enum and parameter properties, so there it runs the JavaScript TypeScript makes from the program, as the other tests of those features do.
- **Servers** never end by themselves, so [visit-server.mjs](visit-server.md) starts each one, sends it requests and stops it, once with node and once with the executable, and the two sets of answers must be the same. They listen on port 3000, as in the guides, so the test fails when another program on the machine has that port.

Each program runs in a copy of its folder under `tmp/`, with its packages, so a database it makes does not land in the repository and only its own `package.json` counts. The packages come from npm the first time, with [install-guide-packages.sh](install-guide-packages.md). It prints `PASS` or `FAIL` for each check and goes on after a failure, and exits with code 1 when any failed. [test-smoke.sh](test-smoke.md) runs every smoke test at once.
