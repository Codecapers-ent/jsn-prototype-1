# gen-character-widths.mjs

Writes `src/runtime/character-widths.zig`, the table of how many terminal columns each character takes. `node:readline` uses it to place the cursor.

```sh
node --expose-internals scripts/gen-character-widths.mjs
```

It asks the running node's own `getStringWidth` (`internalBinding('icu')`, which is ICU's East Asian width, general category and emoji data) about every character, and writes the ranges that take no column and the ranges that take two. `--expose-internals` is what lets a script reach it. Run it with the node version `mise.toml` pins, and again when that version changes.

To write the file somewhere else, name it: `node --expose-internals scripts/gen-character-widths.mjs /tmp/widths.zig`.
