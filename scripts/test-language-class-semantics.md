# test-language-class-semantics.sh

A smoke test of how classes behave at the edges. It compiles each example in `examples/language/class-semantics` with the given compiler, runs the executable and checks that it prints exactly the output in the `.out` file beside the example, which node printed for the same program, and exits with code 0. An example with a `.exit-code` file beside it ends with an uncaught exception, and the executable must exit with that code instead. Each example that exits with code 0 is run again with a standard output that every write fails on, and must then exit with code 1.

The examples cover `super.x = value` writing to `this` rather than to the parent prototype, `super` inside arrow functions and object literal methods, `class extends null`, the `TypeError` from extending a value that is not a constructor, a heritage expression that runs once per class definition, class fields that are defined rather than assigned so an inherited setter does not run, the order of own properties that fields create, and the order in which field initializers and constructor bodies run around `super()`.

```sh
zig build
scripts/test-language-class-semantics.sh zig-out/bin/jsn
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to test. |

It uses `run_example_folder_smoke_tests` from the shared steps in [smoke-test-lib.sh](smoke-test-lib.md). It prints `PASS` or `FAIL` for each example and goes on after a failure. It exits with code 0 and prints `PASS` when every example passes, and exits with code 1 and prints `FAIL` with the number of failed examples otherwise. [examples/language/README.md](../examples/language/README.md) says how to add an example and make its `.out` file.
