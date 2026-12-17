# test-builtins-temporal.sh

A smoke test of the built-in objects. It runs each `.js` file in `examples/builtins/temporal` and its subfolders with node v26, compiles it with the given compiler and runs the executable. Node and the executable both run from the file's folder. The executable must give exactly node's standard output, standard error, order of lines with both streams in one file, and exit codes, also when every write to standard output fails. A file that another example imports is checked as an entry too, since node runs it as one.

The examples cover `Temporal.Duration`: making durations, arithmetic, comparing, rounding, totals, strings and the errors for bad fields, options and receivers. They also cover `Temporal.Instant`, `Temporal.Now` and `Date.prototype.toTemporalInstant`: epochs, parsing, arithmetic, differences, rounding, strings in time zones and their errors; and `Temporal.PlainDate` and `Temporal.Now.plainDateISO`: dates from numbers, fields and strings, the calendar getters, arithmetic, differences with rounding, `with`, strings and their errors; and `Temporal.PlainTime` and `Temporal.Now.plainTimeISO`: times from numbers, fields and strings, arithmetic, differences, rounding, `with`, strings and their errors; and `Temporal.PlainDateTime`, `PlainDate.prototype.toPlainDateTime` and `Temporal.Now.plainDateTimeISO`: date-times from numbers, fields and strings, arithmetic across midnight, differences in every unit, rounding, `with`, strings and their errors; and `Temporal.PlainYearMonth`, `Temporal.PlainMonthDay`, `PlainDate.prototype.toPlainYearMonth` and `PlainDate.prototype.toPlainMonthDay`: year-months and month-days from numbers, fields and strings, the leap day, arithmetic, differences, `with`, `toPlainDate`, strings and their errors. [temporal.md](../docs/temporal.md) explains Temporal.

```sh
zig build
scripts/test-builtins-temporal.sh zig-out/bin/jsn
```

| Argument | Required | What it does |
| --- | --- | --- |
| `<compiler>` | Yes | The path of the jsn compiler to test. |

It uses `run_example_folder_smoke_tests` from the shared steps in [smoke-test-lib.sh](smoke-test-lib.md), which need node v26 first on the PATH. It prints `PASS` or `FAIL` for each example, with a diff of each difference from node, and goes on after a failure. It exits with code 0 and prints `PASS` when every example behaves exactly like node, and exits with code 1 and prints `FAIL` with the number of failed examples otherwise. [examples/builtins/README.md](../examples/builtins/README.md) describes how to add an example. [test-smoke.sh](test-smoke.md) runs every smoke test at once, or checks one example.
