# gen-intl-time-zones.mjs

Generates `src/runtime/builtins/intl-time-zone-table.zig`, the time-zone data `Intl.DateTimeFormat` uses: each zone's offsets, transitions and daylight saving rule, the metazones, and the English zone names. [docs/intl.md](../docs/intl.md#time-zones) explains how the runtime uses them.

```sh
node scripts/gen-intl-time-zones.mjs <zoneinfo64.txt> <metaZones.txt> <zone/en.txt> <zone/root.txt> [output]
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<zoneinfo64.txt>` | Yes | ICU's time-zone data, `icu4c/source/data/misc/zoneinfo64.txt`. |
| `<metaZones.txt>` | Yes | ICU's metazone mappings, `icu4c/source/data/misc/metaZones.txt`. |
| `<zone/en.txt>` | Yes | ICU's English zone names, `icu4c/source/data/zone/en.txt`. |
| `<zone/root.txt>` | Yes | ICU's root zone names, `icu4c/source/data/zone/root.txt`. |
| `[output]` | No | The file to write. The default is `src/runtime/builtins/intl-time-zone-table.zig`. |

Take the four files from the ICU source release that matches node's ICU (`node -p process.versions.icu`), with `zoneinfo64.txt` updated to node's tz version (`process.versions.tz`) if node ships a newer one. The script stops with an error if the tz versions differ. `scripts/icu-resource.mjs` parses ICU's resource text format.

The script writes every zone's transitions as times and offset pairs, with the times in 32 bits where they fit, and the final rule that applies after the last one. It writes every metazone's periods for each zone and the English long, short and generic names of each metazone and of the zones that have their own. Node's own `Intl` gives the rest: the IDs `Intl.DateTimeFormat` accepts and the canonical ID each resolves to, the 418 IDs `Intl.supportedValuesOf("timeZone")` lists, and the English country names used in location names. It needs node v26 first on the PATH, and prints how many zones, transitions, IDs and metazones it wrote. Rerun it after a node upgrade, then run `zig build test` and `scripts/test-builtins-intl.sh`.
