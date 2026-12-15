# test-syntax.sh

A smoke test of the parser, checked against node live. For each example in `examples/syntax` it runs [acorn-tree.mjs](acorn-tree.md) under node, which prints acorn's syntax tree of the example in the format of `jsn --parse`, and runs `<compiler> --parse` on the same example. Both must exit with code 0 and print the same tree, byte for byte. No stored tree is read: acorn gives the expected tree on every run.

The examples cover every area of the grammar of a module: literals and escapes, templates, regular expressions, operators and precedence, destructuring, classes, functions in every form, statements and loops, imports and exports in every form, automatic semicolon insertion, comments, line terminators and a byte order mark.

```sh
scripts/install-acorn.sh
zig build
scripts/test-syntax.sh zig-out/bin/jsn
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to test. |

| Environment variable | Required | What it does |
| --- | --- | --- |
| `ACORN_DIRECTORY` | No | The directory whose `node_modules` holds acorn. The default is `tmp/node-tools` in the repository, where [install-acorn.sh](install-acorn.md) installs it. |

It needs node v26 on the PATH and acorn in the acorn directory. It fails with a message that says what to install when node is missing or another version, and one that says to run `scripts/install-acorn.sh` when acorn is missing.

It runs from the repository root with relative paths and compares bytes with `cmp`, so it runs the same on Linux, macOS and Git Bash on Windows. It writes both trees of each example to a temporary directory under `tmp/` and removes it when it ends. It prints `FAIL` for each example that acorn cannot parse, that `--parse` rejects, or whose two trees differ, with a unified diff from `acorn (node)` to `jsn`, and goes on after a failure. It exits with code 0 and prints `PASS` when every example passes, and exits with code 1 and prints `FAIL` with the number of failed examples otherwise.

To add an example, write the `.js` file in `examples/syntax`. Nothing else is needed, since its expected tree comes from acorn on each run.
