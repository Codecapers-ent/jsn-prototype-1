# Temporal

jsn's `Temporal` follows node 26, whose V8 implements Temporal with the temporal_rs library. jsn reads V8's `js-temporal-objects.cc` and temporal_rs's sources for each method and gives node's results and node's error messages, which are mostly temporal_rs's, such as `Temporal error: Duration was not valid.`. `Temporal.Duration` is built; the other classes are coming one at a time.

## Files

| File | What it holds |
| --- | --- |
| `src/runtime/temporal-math.zig` | The units from years to nanoseconds, the nine rounding modes, rounding to an increment, dividing to a Number for `total`, checking an increment against its unit, and writing a fraction of a second. It knows nothing of the runtime. |
| `src/runtime/builtins/temporal.zig` | The `Temporal` namespace, the storage shared by every Temporal object, and the option readers: units, `roundingIncrement`, `roundingMode` and `fractionalSecondDigits`, with V8's errors. |
| `src/runtime/builtins/temporal-duration.zig` | `Temporal.Duration`: its constructor, `from`, `compare`, the getters and the methods. |
| `src/runtime/builtins/duration-record.zig` | Duration records, shared with `Intl.DurationFormat`: reading one from an object or an ISO 8601 string, checking it, balancing a time into units and writing it as a string. [intl.md](intl.md#durationformat) explains the reading and the checks. |

## Storage

Every Temporal object is a `TemporalObject`: an ordinary object followed by twelve 64-bit words, which the garbage collector scans conservatively, so they may hold any integers. A Duration keeps years to milliseconds as one signed 64-bit word each and microseconds and nanoseconds as two words each, a 128-bit integer with the low word first. That is temporal_rs's record: 64-bit fields, 128-bit microseconds and nanoseconds, all of one sign.

V8 builds temporal_rs with its `float64_representable_durations` feature, so whenever a Duration is made its milliseconds, microseconds and nanoseconds are rounded to the nearest double. `new Temporal.Duration(0, 0, 0, 0, 0, 0, 0, 0, 0, 548010788397051000)` is `PT548010788.397051008S` in node and in jsn, because 548010788397051008 is the double nearest the argument.

## Making a Duration

The constructor converts each of its ten arguments with ToIntegerIfIntegral, so `1.5` throws `Expected finite integer.`. The first eight must fit in 64 bits, or it throws `Integer out of range.`; microseconds and nanoseconds go through a double to a 128-bit integer, as temporal_rs does, with its `μs out of range` and `ms out of range` errors. Then the record must be valid: one sign, years, months and weeks below 2^32, and the time, counted in seconds as doubles, below 2^53 seconds.

`Temporal.Duration.from` takes a Duration, a string or an object. A string is parsed with temporal_rs's grammar, so `p1dt12h30m` and `PT0,25S` work and a fraction of an hour or a minute spreads into the smaller units. An object's fields are read in alphabetical order, and a field that is present must be an integral Number; at least one must be present, or it throws `Did not provide any valid Duration fields.`. `with` reads the same partial record and fills the missing fields from the Duration.

## Rounding and totals

`round` and `total` read their options in alphabetical order, as V8 does, and accept a unit name as a string for `smallestUnit` or `unit`. A Duration with years, months or weeks, or a request for one of those units, needs a `relativeTo` date, which jsn reads and checks but does not support yet: it throws `jsn does not support the relativeTo option of Temporal.Duration yet.` until PlainDate and ZonedDateTime are built. Without a calendar unit, days are 24 hours, so the whole duration is one 128-bit count of nanoseconds:

```mermaid
flowchart TD
    A[round options] --> B[Read largestUnit, roundingIncrement, roundingMode, smallestUnit]
    B --> C{Neither unit given?}
    C -->|yes| D[RangeError]
    C -->|no| E[Default largestUnit: the larger of the Duration's largest unit and smallestUnit]
    E --> F{largestUnit smaller than smallestUnit?}
    F -->|yes| D
    F -->|no| G[Check the increment against the unit above smallestUnit]
    G --> H{A calendar unit or relativeTo?}
    H -->|yes| I[RangeError for now]
    H -->|no| J[All the fields as one count of nanoseconds]
    J --> K[Round the count to increment times smallestUnit with the mode]
    K --> L[Balance it into days down to nanoseconds, up to largestUnit]
    L --> M[A new Duration, checked for validity]
```

The rounding modes work on the magnitude and the sign, so `halfCeil` rounds `-2.5` to `-2` and `halfFloor` to `-3`. `total` divides the count of nanoseconds by the unit's length and returns the quotient as the nearest double: exactly when the count is below 2^53, and through a 128-bit float above that, so a large count still gives node's last digit.

`compare` reads `relativeTo` first and returns 0 when every field of the two durations is equal. Otherwise a calendar unit in either needs `relativeTo`, and without one it compares the two durations as counts of nanoseconds. `add` and `subtract` add the two counts and balance the sum up to the larger of the two largest units; a calendar unit in either throws temporal_rs's `Largest unit cannot be a calendar unit when adding two durations.`.

## Strings

`toString` reads `fractionalSecondDigits`, `roundingMode` and `smallestUnit`. `smallestUnit` must be seconds or smaller, and `hour` or `minute` throws `string rounding options cannot have hour or minute smallest unit.`. A precision other than nanoseconds rounds the time without its days, then balances it back up to at least seconds. The string is temporal_rs's: the date units, then `T` and hours, minutes and seconds, with seconds written when every other field is zero, the fraction trimmed of trailing zeros unless a number of digits was asked for, and a leading `-` for a negative Duration. `toJSON` is `toString()`.

`toLocaleString` makes an `Intl.DurationFormat` from its arguments and formats the Duration with it, so it gives English for every locale, as the rest of `Intl` does; node's `toLocaleString("de")` is `1 Tg.` where jsn's is `1 day`. `valueOf` always throws the TypeError that tells you to use `compare`, so `duration + 1` throws.

## How it was checked

Random durations, options and strings, thousands of each, were run through node 26 and jsn: `round`, `total`, `toString`, `from`, `with`, `add`, `subtract`, `compare` and the constructor near every limit give node's results and node's errors. `examples/builtins/temporal` holds the smoke test's examples, which [test-builtins-temporal.sh](../scripts/test-builtins-temporal.md) compares with node on every run.
