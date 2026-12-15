# gen-intl-currency.mjs

Generates `src/runtime/builtins/intl-currency-table.zig`, the currencies jsn's `Intl` knows. `Intl.supportedValuesOf("currency")` lists their codes today, and the table also holds what the later Intl services need for each one in English. [docs/intl.md](../docs/intl.md) explains Intl in jsn.

```sh
node scripts/gen-intl-currency.mjs [output]
```

| Argument | Required | What it does |
| --- | --- | --- |
| `[output]` | No | The file to write. The default is `src/runtime/builtins/intl-currency-table.zig`. |

Node's own `Intl` for `"en"` is the source. For each ISO 4217 code that node's `Intl.supportedValuesOf("currency")` lists, the script records its number of fraction digits, its symbol and narrow symbol, the singular and plural names that `Intl.NumberFormat` writes with `currencyDisplay: "name"`, and the name that `Intl.DisplayNames` gives it. The table holds no pointers, so it needs no relocations in the runtime image. It needs node v26 first on the PATH, and prints how many currencies it wrote. Rerun it after a node upgrade, then run `zig build test`.
