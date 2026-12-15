# gen-intl-unit.mjs

Generates `src/runtime/builtins/intl-unit-table.zig`, the English unit names `Intl.NumberFormat` writes with `style: "unit"`. [docs/intl.md](../docs/intl.md) explains Intl in jsn.

```sh
node scripts/gen-intl-unit.mjs [output]
```

| Argument | Required | What it does |
| --- | --- | --- |
| `[output]` | No | The file to write. The default is `src/runtime/builtins/intl-unit-table.zig`. |

Node's own `Intl` for `"en"` is the source. Every English unit pattern is the number followed by the unit, with or without a space, and the script stops with an error if one is not. For each unit that `Intl.supportedValuesOf("unit")` lists and each `unitDisplay` (long, short and narrow), it records the text after a number whose plural category is one (1) and after any other number (2). For a compound such as `kilometer-per-hour`, the text is the first unit's followed by what the second unit adds after `meter` in `meter-per-<unit>`. The script tries every one of the 6,075 compounds and records the ones that do not follow that rule, such as `mile-per-gallon`, as exceptions. It needs node v26 first on the PATH, and prints how many units, compounds and exceptions it wrote. Rerun it after a node upgrade, then run `zig build test`.
