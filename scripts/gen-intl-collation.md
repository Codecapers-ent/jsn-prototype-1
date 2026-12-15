# gen-intl-collation.mjs

Generates `src/runtime/builtins/intl-collation-table.zig`, the collation elements that `Intl.Collator` and `String.prototype.localeCompare` use. [docs/intl.md](../docs/intl.md) explains how the collator uses them.

```sh
node scripts/gen-intl-collation.mjs [output]
```

| Argument | Required | What it does |
| --- | --- | --- |
| `[output]` | No | The file to write. The default is `src/runtime/builtins/intl-collation-table.zig`. |

Node's own `Intl.Collator` for `"en"`, which is ICU's root collation, is the source. The script takes every assigned code point of Basic Latin, Latin-1, Latin Extended-A and B, Greek, Cyrillic, General Punctuation and Currency Symbols that is its own canonical decomposition. It sorts them with the full collator and numbers the groups that the collator with `sensitivity: "base"` finds: each group's number is its primary weight. Within a group, a code point whose accent differs from the group's first one gets an accent element, placed between the combining marks whose accents sort around it, and code points with the same accent are numbered in order for the tertiary weight. A code point that sorts like two letters, such as `æ` or `ß`, gets the elements of both letters. Code points that sort as nothing, such as the soft hyphen, get no elements. It also records the secondary weight of each combining mark from U+0300 to U+036F, and which code points `ignorePunctuation` skips. It needs node v26 first on the PATH, and prints how many code points and primary groups it wrote. Rerun it after a node upgrade, then run `zig build test`.
