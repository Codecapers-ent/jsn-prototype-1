# gen-unicode-segmentation.mjs

Generates `src/runtime/unicode-segmentation-table.zig`, the Unicode properties that `Intl.Segmenter` uses to find boundaries. [docs/intl.md](../docs/intl.md#segmenter) explains how the runtime uses them.

```sh
node scripts/gen-unicode-segmentation.mjs <ppucd.txt> [output]
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<ppucd.txt>` | Yes | ICU's preparsed Unicode Character Database, `icu4c/source/data/unidata/ppucd.txt`. |
| `[output]` | No | The file to write. The default is `src/runtime/unicode-segmentation-table.zig`. |

Take `ppucd.txt` from the ICU source release that matches node's ICU (`node -p process.versions.icu`), so the properties are the ones node's break rules use. The script stops when the file's Unicode version is not node's (`process.versions.unicode`).

For every code point it reads the properties the break rules name: Grapheme_Cluster_Break, Indic_Conjunct_Break, Extended_Pictographic, Word_Break and Sentence_Break, whether it is in the Han or Hiragana script, whether it is Ideographic, and whether its Line_Break is Complex_Context, which marks the scripts ICU breaks into words with a dictionary. A code point inside a block takes the file's defaults, then its block's values, then its own line's; one outside every block takes the defaults and its own line's. It packs the properties into one 32-bit number per code point and writes the runs of equal numbers, which `unicode-segmentation.zig` searches.

Before it writes, it checks every code point's General_Category, Extended_Pictographic, Ideographic, Han and Hiragana against node's RegExp, and stops at the first difference. It prints how many runs it wrote. Rerun it after a node upgrade that changes the Unicode version, then run `zig build test` and compare `Intl.Segmenter` with node on random text.
