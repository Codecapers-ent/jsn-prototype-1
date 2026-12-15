# test-syntax-errors.sh

A smoke test of the parser's errors, checked against node live. Each example in `examples/syntax-errors` holds one syntax error. For each, it runs `node --check` (examples/package.json makes node check each file as an ES module) and `<compiler> --parse`, and checks that both reject the example and that both put the error on the same line. Node gives the line at the end of the first line of its standard error, `<path>:<line>`, and jsn gives it in its error, `examples/syntax-errors/<name>.js:<line>:<column>: <message>`, with exit code 1. No stored error is read.

The examples cover errors in every area of the grammar of a module: tokens, literals and escapes, regular expressions, assignment targets and patterns, functions and classes, statements, early errors such as names declared twice, and imports and exports. The first line of each example is a comment that names its error.

```sh
zig build
scripts/test-syntax-errors.sh zig-out/bin/jsn
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to test. |

It needs node v26 on the PATH, and fails with a message that says what to install when node is missing or another version.

An example that node v26 accepts fails, since node then cannot confirm its error. V8 leaves out a few early errors of ECMAScript 2025, such as `++f()`, which it throws only when the line runs. The test lists every such example at the end.

It runs from the repository root with relative paths, so it runs the same on Linux, macOS and Git Bash on Windows. It writes each error to a temporary directory under `tmp/` and removes it when it ends. It prints `FAIL` with both errors for each example that node accepts, that jsn does not reject with exit code 1, or whose error is on another line in node and in jsn, and goes on after a failure. It exits with code 0 and prints `PASS` when every example passes, and exits with code 1 and prints `FAIL` with the number of failed examples otherwise.

To add an example, write the `.js` file in `examples/syntax-errors`, with a first-line comment that names its error, and check that node rejects it for that error.
