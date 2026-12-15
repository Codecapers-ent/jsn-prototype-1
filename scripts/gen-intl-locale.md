# gen-intl-locale.mjs

Generates `src/runtime/builtins/intl-locale-table.zig`, the locale data `Intl.Locale` and language tag canonicalization use: aliases, likely subtags, and what each region and language has for calendars, the week, hour cycles, time zones, numbering systems, collations and text direction. [docs/intl.md](../docs/intl.md) explains how the runtime uses it.

```sh
node scripts/gen-intl-locale.mjs [output]
```

| Argument | Required | What it does |
| --- | --- | --- |
| `[output]` | No | The file to write. The default is `src/runtime/builtins/intl-locale-table.zig`. |

Node's own `Intl` is the source. The script tries every two and three letter language code, every four letter script code and every two letter and three digit region code, and records the ones node canonicalizes to something else as aliases. It records likely subtags with ICU's lookup order and adds an exception wherever that lookup would not give what node's `maximize` gives, for every language with data across every country, macro region and script, and for `und` with every script, country and macro region. It then checks all of those again and stops with an error if any still differs. Region facts come from `und` with the region. Hour cycles add an exception wherever a language in a region differs from the region's. Numbering systems and collations come from the language, with exceptions keyed by the language, its likely script and the region wherever node differs from that rule. The run takes about half an hour.

The table holds numbers and offsets into one string, with no pointers, so it needs no relocations in the runtime image. The script needs node v26 first on the PATH, takes about a quarter of an hour, and prints how many entries it wrote. Rerun it after a node upgrade, then run `zig build test` and `scripts/test-builtins-intl.sh`.
