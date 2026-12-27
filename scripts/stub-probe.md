# stub-probe.js

The code every stub probe starts with. It is not run on its own: [check-compat-node.sh](check-compat-node.md) and [bun-api.mjs](bun-api.md) put it at the start of each probe they write, and `compat_probe_stubs` in [compat-lib.sh](compat-lib.md) compiles and runs the probes with jsn.

| Function | What it does |
| --- | --- |
| `probe(name, holder, value)` | Calls the function `value` with `holder` as `this` and no arguments, and constructs it with none. Prints `STUB`, a tab and the name when either throws an error whose code is `ERR_NOT_IMPLEMENTED`, or gives a promise that rejects with one at once. Prints `TRY`, a tab and the name first. |
| `finishProbe()` | Prints `DONE` and ends the program. |

jsn's stubs throw before they look at their arguments, and a function that works throws an argument error or returns, so a call with no arguments tells the two apart. `probe` skips the names in `skip`, which end or copy the program. When a probe stops early, `compat_probe_stubs` adds the name it stopped at to that line and runs the probe again.
