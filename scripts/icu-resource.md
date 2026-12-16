# icu-resource.mjs

Parses ICU's resource text format, the `.txt` files under `icu4c/source/data`, for [gen-intl-time-zones.mjs](gen-intl-time-zones.md) and [gen-intl-date-data.mjs](gen-intl-date-data.md). It is a module, not run on its own.

| Export | What it does |
| --- | --- |
| `parse_icu(text)` | Parses one file's text and returns `{ name, root }`. Every table or array is a node `{ map, list }`: `map` holds a table's named items in order, and `list` an array's items or a resource's values. A node with a type such as `:intvector` or `:alias` keeps it as `type`. Strings lose their quotes and `\u` escapes are decoded, integers become numbers, and comments are skipped. |

It reads only what those scripts need, and leaves following an alias to the caller.
