# gen-intl-display-names.mjs

Generates `src/runtime/builtins/intl-display-names-table.zig`, the English names that `Intl.DisplayNames` gives languages, dialects, regions, scripts, variants and calendars. [docs/intl.md](../docs/intl.md) explains Intl in jsn and how `of()` puts these names together.

```sh
node scripts/gen-intl-display-names.mjs <en.xml> [output]
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<en.xml>` | Yes | CLDR's `common/main/en.xml` for the CLDR version node uses (48 for node v26), from the unicode-org/cldr repository. Only its lists of dialect, variant and calendar keys are read. |
| `[output]` | No | The file to write. The default is `src/runtime/builtins/intl-display-names-table.zig`. |

Node's own `Intl.DisplayNames` for `"en"` is the source of every name. The script asks it about every canonical two and three letter language code, every two letter and three digit region code, and every four letter script code in title case, and keeps the ones with a name, long and short. For dialects it asks about the language and script or region keys CLDR's English names, such as `en_US`, and keeps those whose name differs from the standard one; it then checks every language with every region and script, and stops with an error if node names a dialect the list missed. It also checks that a region or script is named inside a language's name exactly as it is alone, with brackets for parentheses, which `of()` relies on. Variants and calendars come from CLDR's lists, with the names node gives them; for calendars it adds `gregory` and `ethioaa`, the codes V8 renames before it asks ICU. It stops with an error if the narrow style ever differs from the short one. The tables hold no pointers, so they need no relocations in the runtime image. It needs node v26 first on the PATH, takes about ten seconds, and prints how many names it wrote. Rerun it after a node upgrade, then run `zig build test`.
