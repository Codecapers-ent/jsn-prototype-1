# gen-windows-zones.mjs

Generates `src/runtime/builtins/windows-time-zone-table.zig`, the map from the names Windows gives its time zones to the zones of the tz database. A program on Windows uses it to find the machine's time zone. [docs/intl.md](../docs/intl.md#the-machines-time-zone) explains how.

```sh
node scripts/gen-windows-zones.mjs <windowsZones.txt> [output]
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<windowsZones.txt>` | Yes | ICU's Windows zones, `icu4c/source/data/misc/windowsZones.txt`. |
| `[output]` | No | The file to write. The default is `src/runtime/builtins/windows-time-zone-table.zig`. |

Take the file from the ICU source release that matches node's ICU (`node -p process.versions.icu`). `scripts/icu-resource.mjs` parses ICU's resource text format.

ICU takes the first zone of the list a Windows zone has for the user's region, and the world's zone when it has none for that region. The table leaves out the regions whose first zone is the world's, because the answer is the same without them. Rerun the script after a node upgrade, then run the unit tests.
