# test-node-test.sh

A smoke test of the built-in Node.js modules. It runs each `.js` file in `examples/node/test` with node v26, compiles it with the given compiler and runs the executable, in both the spec reporter form node uses by default and the tap form. Node selects tap with `--test-reporter=tap`; a compiled program cannot receive node's flags, so jsn selects it with the `NODE_TEST_REPORTER` environment variable instead. The reporter lines carry durations, which differ on every run, so both outputs have their durations normalised before they are compared. Everything else must match exactly: standard output, standard error and exit codes.

The examples cover `node:test`: suites with hooks, skip and todo, diagnostics, subtests, plan, a callback test and an expected failure; the mock object, its methods, getters, properties and timers; the module surface, names, lengths and registered assertions; and the `run` stream with no files.

```sh
zig build
scripts/test-node-test.sh zig-out/bin/jsn
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to test. |

It prints `PASS` or `FAIL` for each example in each reporter form, with a diff of each difference from node, and goes on after a failure. It exits with code 0 when every example behaves like node, and with code 1 otherwise. [examples/node/README.md](../examples/node/README.md) describes how to add an example.
