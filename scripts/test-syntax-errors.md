# test-syntax-errors.sh

A smoke test of the parser's errors. It runs `<compiler> --parse` on each example in `examples/syntax-errors`, each of which holds one syntax error, and checks that it exits with code 1 and prints, byte for byte, the line in the `.error` file beside the example on standard error: `examples/syntax-errors/<name>.js:<line>:<column>: <message>`.

The examples cover errors in every area of the grammar of a module: tokens, literals and escapes, regular expressions, assignment targets and patterns, functions and classes, statements, early errors such as names declared twice, and imports and exports. The first line of each example is a comment that names its error, and acorn rejects each one.

```sh
zig build
scripts/test-syntax-errors.sh zig-out/bin/jsn
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to test. |

It runs from the repository root with relative paths, so the path in each message is the same on every platform, and compares bytes with `cmp`, so it runs the same on Linux, macOS and Git Bash on Windows. It writes each error to a temporary directory under `tmp/` and removes it when it ends. It prints `FAIL` with the differences for each example whose exit code or error is wrong and goes on after a failure. It exits with code 0 and prints `PASS` when every example passes, and exits with code 1 and prints `FAIL` with the number of failed examples otherwise.

To add an example, write the `.js` file, check that acorn rejects it for the intended reason, and save the error line the compiler prints, after reading it over:

```sh
zig-out/bin/jsn --parse examples/syntax-errors/<name>.js 2> examples/syntax-errors/<name>.error
```
