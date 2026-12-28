# acorn-tree.mjs

Prints acorn's syntax tree of a file, parsed as an ECMAScript 2025 module, in the format of `jsn --parse`, which `src/lib/syntax-tree-printer.zig` writes and [docs/language.md](../docs/language.md) describes in "Printing the syntax tree". The two outputs can be compared byte for byte, so it gives the expected tree for a file. [check-test262-parser.sh](check-test262-parser.md) runs it as `<acorn-directory>/tree.mjs`, so copy it there before a check.

```sh
mkdir -p /tmp/acorncheck && npm install --prefix /tmp/acorncheck acorn test262-parser-tests
node scripts/acorn-tree.mjs examples/syntax/classes.js
cp scripts/acorn-tree.mjs /tmp/acorncheck/tree.mjs
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<file>` | Yes | The file to parse. |
| `<acorn-directory>` | No | The directory whose `node_modules` holds `acorn`. The default is `/tmp/acorncheck`. |

With `--batch <list-file>` in place of `<file>`, it reads lines of `<file>\t<output-file>` from the list and writes each file's tree to its output file, or an empty file where acorn finds a syntax error, all in one process, as the parser check does for its thousands of tree files.

It prints one line for each node, indented two spaces deeper than its parent: the field name, the node type, then the node's name or value and its flags. A string literal prints its value as `JSON.stringify` writes it, and a number, BigInt or regular expression literal prints its source text. A string field prints as `name=value`, such as `operator=+` or `kind=let`, and a flag prints its name only when it is true. Fields come in the order acorn adds them to the node, and a field that is null or an empty list prints no line. It leaves out the positions, `sourceType` and `directive`. It walks the tree with its own stack, so a deep tree does not run out of stack.

It needs `node`. It exits with code 0 after printing the tree, with code 1 and acorn's message on standard error when the file has a syntax error, and with code 2 when no file is given.
