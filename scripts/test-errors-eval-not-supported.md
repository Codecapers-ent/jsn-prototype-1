# test-errors-eval-not-supported.sh

A smoke test that jsn does not support `eval`. jsn compiles programs ahead of time to native executables and has no compiler at run time for source text in a caller's scope, so:

- a direct call `eval(...)` is a compile-time error, reported like other syntax errors with file, line and column: `<file>:<line>:<column>: eval is not supported: jsn compiles programs ahead of time`, with exit code 1;
- the global `eval` function, reached by an indirect call such as `(0, eval)(text)` or `globalThis.eval(text)`, throws an `EvalError` with the same message at run time.

The test uses the examples in `examples/errors/eval-not-supported`:

| File | What it checks |
| --- | --- |
| `direct-eval.js` | Compiling it exits with code 1 and prints exactly the line in `direct-eval.error` on standard error. |
| `indirect-eval.js` | It compiles, and the executable, run from the example folder, prints exactly `indirect-eval.expected` and exits with code 0. It also checks that a property named `eval` and other uses of the name stay fine. |

`indirect-eval.expected` is jsn's own output, not node's, because node runs `eval`.

```sh
zig build
scripts/test-errors-eval-not-supported.sh zig-out/bin/jsn
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to test. |

It runs from the repository root with relative paths, so the path in the error is the same on every platform, and writes its files to a temporary directory under `tmp/`, which it removes when it ends. It prints `FAIL` with the differences for each check that fails, exits with code 0 and prints `PASS` when both pass, and exits with code 1 otherwise.
