# test-language-exceptions.sh

A smoke test of exceptions. It compiles each example in `examples/language/exceptions` with the given compiler, runs the executable and checks that it prints exactly the output in the `.out` file beside the example, which node printed for the same program, and exits with code 0. An example with a `.exit-code` file beside it ends with an uncaught exception, and the executable must exit with that code instead. Each example that exits with code 0 is run again with a standard output that every write fails on, and must then exit with code 1.

The examples cover `throw`, `catch` and `finally` in their nested forms, `finally` overriding `return` and `throw` and running for `break` and `continue`, every built-in error type, Error subclasses and rethrowing, and programs that end with an uncaught exception.

```sh
zig build
scripts/test-language-exceptions.sh zig-out/bin/jsn
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to test. |

It uses `run_example_folder_smoke_tests` from the shared steps in [smoke-test-lib.sh](smoke-test-lib.md). It prints `PASS` or `FAIL` for each example and goes on after a failure. It exits with code 0 and prints `PASS` when every example passes, and exits with code 1 and prints `FAIL` with the number of failed examples otherwise. [examples/language/README.md](../examples/language/README.md) says how to add an example and make its `.out` file.
