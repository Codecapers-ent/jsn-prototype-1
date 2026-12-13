# gen-unicode-properties.mjs

Generates `src/runtime/unicode-properties.zig`, the code point ranges (and, for the properties of strings, the strings) of every Unicode property that ECMA-262 2025 allows in `\p{...}` and `\P{...}`: the binary properties of table 67, the General_Category values of table 68 with their aliases, every Script and Script_Extensions value with its aliases, and the v-flag properties of strings (Basic_Emoji, Emoji_Keycap_Sequence, RGI_Emoji_Modifier_Sequence, RGI_Emoji_Flag_Sequence, RGI_Emoji_Tag_Sequence, RGI_Emoji_ZWJ_Sequence, RGI_Emoji). The data comes from the running node's own RegExp engine, so the tables follow that node's Unicode version (node v22: Unicode 16 for most data).

```sh
node scripts/gen-unicode-properties.mjs src/runtime/unicode-properties.zig /tmp/test262/test/built-ins/RegExp/property-escapes/generated/strings
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<output>` | No | The Zig file to write. Default `src/runtime/unicode-properties.zig`. |
| `<strings-dir>` | No | test262's `built-ins/RegExp/property-escapes/generated/strings` folder. Its `matchStrings` lists are the candidate strings of the properties of strings; only those that this node's `/^\p{...}$/v` matches are kept. Default `/tmp/test262/test/built-ins/RegExp/property-escapes/generated/strings`. |

Script aliases are found by trying every four-letter code against node and grouping codes and long names (a list in the script) by equal ranges. It takes about 15 seconds and exits with code 0, or throws when a file cannot be read.
