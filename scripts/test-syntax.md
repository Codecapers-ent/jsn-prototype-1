# test-syntax.sh

A smoke test of the parser. It runs `<compiler> --parse` on each example in `examples/syntax` and checks that it exits with code 0 and prints, byte for byte, the syntax tree in the `.tree` file beside the example, which acorn gave for the same file.

The examples cover every area of the grammar of a module: literals and escapes, templates, regular expressions, operators and precedence, destructuring, classes, functions in every form, statements and loops, imports and exports in every form, automatic semicolon insertion, comments, line terminators and a byte order mark.

```sh
zig build
scripts/test-syntax.sh zig-out/bin/jsn
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to test. |

It runs from the repository root with relative paths and compares bytes with `cmp`, so it runs the same on Linux, macOS and Git Bash on Windows. It writes each tree to a temporary directory under `tmp/` and removes it when it ends. It prints `FAIL` with the differences for each example whose tree is wrong and goes on after a failure. It exits with code 0 and prints `PASS` when every example passes, and exits with code 1 and prints `FAIL` with the number of failed examples otherwise.

To add an example, write the `.js` file and make its `.tree` file with acorn's tree in the format of `--parse`, for example with the `tree.mjs` that [check-test262-parser.sh](check-test262-parser.md) uses:

```sh
node /tmp/acorncheck/tree.mjs examples/syntax/<name>.js > examples/syntax/<name>.tree
```
