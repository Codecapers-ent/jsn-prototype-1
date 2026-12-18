# gen-intl-date-data.mjs

Generates `src/runtime/builtins/intl-date-table.zig`, the English calendar data `Intl.DateTimeFormat` formats with. [docs/intl.md](../docs/intl.md#datetimeformat) explains how the runtime uses it.

```sh
node scripts/gen-intl-date-data.mjs <locales/en.txt> <locales/root.txt> <misc/dayPeriods.txt> [output]
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<locales/en.txt>` | Yes | ICU's English locale data, `icu4c/source/data/locales/en.txt`. |
| `<locales/root.txt>` | Yes | ICU's root locale data, `icu4c/source/data/locales/root.txt`, which English falls back to. |
| `<misc/dayPeriods.txt>` | Yes | ICU's day-period rules, `icu4c/source/data/misc/dayPeriods.txt`. |
| `[output]` | No | The file to write. The default is `src/runtime/builtins/intl-date-table.zig`. |

Take the files from the ICU source release that matches node's ICU (`node -p process.versions.icu`). `scripts/icu-resource.mjs` parses ICU's resource text format, and the script looks each resource up in `en` and then in `root`, following aliases, as ICU does.

From the Gregorian calendar it writes the month, weekday and era names in each width and context, the AM and PM markers, the day-period names and English's rules for which hours each period covers, the standard date and time patterns with their glue, the skeleton table ICU's DateTimePatternGenerator starts from, the append items, and the interval patterns of ICU's DateIntervalFormat. The interval skeletons are written in the order ICU's hash table gives them, because ICU picks the first of two equally near skeletons in that order. It writes the standard patterns, the skeleton table, the append items and the interval patterns once more from the `iso8601` calendar, with names that start with `iso8601_`, for `Intl.DateTimeFormat`'s ISO 8601 calendar; `calendar_data(calendar)` reads one calendar's and `emit_calendar` writes them. It prints how many formats and interval skeletons it wrote for each calendar. Rerun it after a node upgrade, then run `zig build test` and `scripts/test-builtins-intl.sh`.
