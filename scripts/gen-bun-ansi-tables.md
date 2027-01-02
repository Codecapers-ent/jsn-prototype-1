# gen-bun-ansi-tables.mjs

Writes `src/runtime/builtins/bun-ansi-tables.zig`, the tables `Bun.stringWidth`, `Bun.sliceAnsi` and `Bun.wrapAnsi` measure code points with.

It reads two files:

- Bun's `src/jsc/bindings/stringWidthTables.h`, from the Bun release jsn targets;
- ICU's `icu4c/source/data/unidata/ppucd.txt`, from the ICU release that Bun holds, for the East Asian Width property that the `perCodePoint` option reads.

Run it from the repository:

```sh
node scripts/gen-bun-ansi-tables.mjs <stringWidthTables.h> <ppucd.txt>
```
