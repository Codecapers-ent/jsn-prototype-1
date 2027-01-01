# Temporal

jsn's `Temporal` follows node 26, whose V8 implements Temporal with the temporal_rs library. jsn reads V8's `js-temporal-objects.cc` and temporal_rs's sources for each method and gives node's results and node's error messages, which are mostly temporal_rs's, such as `Temporal error: Duration was not valid.`. `Temporal.Duration`, `Temporal.Instant`, `Temporal.PlainDate`, `Temporal.PlainTime`, `Temporal.PlainDateTime`, `Temporal.PlainYearMonth`, `Temporal.PlainMonthDay`, `Temporal.ZonedDateTime`, every function of `Temporal.Now` and `Date.prototype.toTemporalInstant` are built. jsn knows only the `iso8601` calendar, as the [PlainDate](#plaindate) section explains.

node 26.15.0 links temporal_rs 0.2.4 and its string parser ixdtf 0.6.5, which are older than those libraries' current sources and behave differently in places. jsn follows those two versions.

## Files

| File | What it holds |
| --- | --- |
| `src/runtime/temporal-math.zig` | The units from years to nanoseconds, the nine rounding modes, rounding to an increment, dividing to a Number for `total`, checking an increment against its unit, and writing a fraction of a second. It knows nothing of the runtime. |
| `src/runtime/builtins/temporal.zig` | The `Temporal` namespace, the storage shared by every Temporal object, and the option readers: units, `roundingIncrement`, `roundingMode` and `fractionalSecondDigits`, with V8's errors. |
| `src/runtime/builtins/temporal-duration.zig` | `Temporal.Duration`: its constructor, `from`, `compare`, the getters and the methods. |
| `src/runtime/builtins/temporal-relative-to.zig` | The `relativeTo` option of a Duration's `compare`, `round` and `total`: reading it (GetTemporalRelativeToOption), the end of a duration from it, and rounding, totalling and comparing against the two ends. [Relative to a date](#relative-to-a-date) explains it. |
| `src/runtime/temporal-parse.zig` | The ISO 8601 and RFC 9557 string grammar: date-times, instants, times, year-months, month-days and time zone identifiers, ported from ixdtf 0.6.5 with the checks temporal_rs 0.2.4 adds. It knows nothing of the runtime. |
| `src/runtime/temporal-iso.zig` | ISO calendar arithmetic on epoch days and nanoseconds, and writing dates, times and offsets as Temporal writes them. It knows nothing of the runtime. |
| `src/runtime/temporal-calendar.zig` | The ISO calendar's date arithmetic: the limits of a date, ISO weeks, days of the week and year, adding years, months, weeks and days, the difference of two dates by its largest unit, and rounding that difference with a carry into the larger units. It knows nothing of the runtime. |
| `src/runtime/builtins/temporal-plain-date.zig` | `Temporal.PlainDate`: its constructor, `from`, `compare`, the getters, the methods, and the readers of calendars, month codes, date fields and the `overflow` option. |
| `src/runtime/builtins/temporal-plain-time.zig` | `Temporal.PlainTime`: its constructor, `from`, `compare`, the getters, the methods, the readers of time fields and the time-of-day arithmetic that PlainDateTime shares. |
| `src/runtime/builtins/temporal-plain-date-time.zig` | `Temporal.PlainDateTime`: its constructor, `from`, `compare`, the getters, the methods, the reader of date and time fields, and `PlainDate.prototype.toPlainDateTime`. |
| `src/runtime/builtins/temporal-plain-year-month.zig` | `Temporal.PlainYearMonth`: its constructor, `from`, `compare`, the getters, the methods, `PlainDate.prototype.toPlainYearMonth`, and the `toLocaleString` that PlainMonthDay shares. |
| `src/runtime/builtins/temporal-plain-month-day.zig` | `Temporal.PlainMonthDay`: its constructor, `from`, the getters, the methods and `PlainDate.prototype.toPlainMonthDay`. |
| `src/runtime/builtins/temporal-time-zone.zig` | Temporal's time zones: a named zone from the zone table that `Intl` uses, or a fixed offset in minutes, read from an identifier or a date-time string, with the offset at an instant, the host's zone, the instants a wall-clock time can name, disambiguation, the start of a day and the zone's transitions. |
| `src/runtime/builtins/temporal-zoned-date-time.zig` | `Temporal.ZonedDateTime`: its constructor, `from`, `compare`, the getters, the methods, InterpretISODateTimeOffset, and `toZonedDateTime` and `toZonedDateTimeISO` on PlainDate, PlainDateTime and Instant with `Temporal.Now.zonedDateTimeISO`. |
| `src/runtime/builtins/temporal-instant.zig` | `Temporal.Instant`: its constructor, `from`, the epoch statics, `compare`, the getters and the methods. |
| `src/runtime/builtins/temporal-now.zig` | `Temporal.Now`: `instant`, `plainDateISO`, `plainDateTimeISO`, `plainTimeISO`, `timeZoneId`, and `zonedDateTimeISO` from `temporal-zoned-date-time.zig`. |
| `src/runtime/builtins/duration-record.zig` | Duration records, shared with `Intl.DurationFormat`: reading one from an object or an ISO 8601 string, checking it, balancing a time into units and writing it as a string. [intl.md](intl.md#durationformat) explains the reading and the checks. |

## Storage

Every Temporal object is a `TemporalObject`: an ordinary object followed by twelve 64-bit words, which the garbage collector scans conservatively, so they may hold any integers. An Instant keeps its nanoseconds since the epoch in words 0 and 1, a 128-bit integer. A Duration keeps years to milliseconds as one signed 64-bit word each and microseconds and nanoseconds as two words each, a 128-bit integer with the low word first. That is temporal_rs's record: 64-bit fields, 128-bit microseconds and nanoseconds, all of one sign. A PlainDate keeps its ISO year as a signed 64-bit word 0, its month in word 1 and its day in word 2. A PlainTime keeps its nanoseconds since midnight in word 0. A PlainDateTime keeps its date in words 0 to 2 as a PlainDate does and its nanoseconds since midnight in word 3. A PlainYearMonth and a PlainMonthDay keep a whole ISO date in words 0 to 2 as a PlainDate does: a year-month's day is its reference day, which is 1 unless the constructor was given another, and a month-day's year is its reference year, which is 1972 unless the constructor was given another. A ZonedDateTime keeps its epoch nanoseconds in words 0 and 1 as an Instant does, its time zone's kind in word 2 (0 for a named zone, 1 for an offset) and, in word 3, the zone's entry in the zone table or its offset in minutes. `compare` and `equals` look at the reference day and year too, as node's do.

V8 builds temporal_rs with its `float64_representable_durations` feature, so whenever a Duration is made its milliseconds, microseconds and nanoseconds are rounded to the nearest double. `new Temporal.Duration(0, 0, 0, 0, 0, 0, 0, 0, 0, 548010788397051000)` is `PT548010788.397051008S` in node and in jsn, because 548010788397051008 is the double nearest the argument.

## Making a Duration

The constructor converts each of its ten arguments with ToIntegerIfIntegral, so `1.5` throws `Expected finite integer.`. The first eight must fit in 64 bits, or it throws `Integer out of range.`; microseconds and nanoseconds go through a double to a 128-bit integer, as temporal_rs does, with its `μs out of range` and `ms out of range` errors. Then the record must be valid: one sign, years, months and weeks below 2^32, and the time, counted in seconds as doubles, below 2^53 seconds.

`Temporal.Duration.from` takes a Duration, a string or an object. A string is parsed with temporal_rs's grammar, so `p1dt12h30m` and `PT0,25S` work and a fraction of an hour or a minute spreads into the smaller units. An object's fields are read in alphabetical order, and a field that is present must be an integral Number; at least one must be present, or it throws `Did not provide any valid Duration fields.`. `with` reads the same partial record and fills the missing fields from the Duration.

## Rounding and totals

`round` and `total` read their options in alphabetical order, as V8 does, and accept a unit name as a string for `smallestUnit` or `unit`. A Duration with years, months or weeks, or a request for one of those units, needs a `relativeTo` date, as [Relative to a date](#relative-to-a-date) explains. Without `relativeTo`, days are 24 hours, so the whole duration is one 128-bit count of nanoseconds:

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
    H -->|yes| I[Round against the two ends, under Relative to a date]
    H -->|no| J[All the fields as one count of nanoseconds]
    J --> K[Round the count to increment times smallestUnit with the mode]
    K --> L[Balance it into days down to nanoseconds, up to largestUnit]
    L --> M[A new Duration, checked for validity]
```

The rounding modes work on the magnitude and the sign, so `halfCeil` rounds `-2.5` to `-2` and `halfFloor` to `-3`. `total` divides the count of nanoseconds by the unit's length and returns the quotient as the nearest double: exactly when the count is below 2^53, and through a 128-bit float above that, so a large count still gives node's last digit.

`compare` reads `relativeTo` first and returns 0 when every field of the two durations is equal. Otherwise a calendar unit in either needs `relativeTo`, and without one it compares the two durations as counts of nanoseconds. `add` and `subtract` add the two counts and balance the sum up to the larger of the two largest units; a calendar unit in either throws temporal_rs's `Largest unit cannot be a calendar unit when adding two durations.`.

## Relative to a date

`compare`, `round` and `total` read `relativeTo` with GetTemporalRelativeToOption in `temporal-relative-to.zig`. A ZonedDateTime gives its instant and time zone. A PlainDate gives its date, and a PlainDateTime gives its date without its time. A property bag gives its calendar, then its fields in alphabetical order with `offset` and `timeZone` among them, and a string is parsed as a date-time; either one without a time zone is a date, and either one with a time zone is resolved to an instant with the `compatible` disambiguation and the offset checked with `reject`. A string with `Z` and no time zone annotation throws, as does a fraction of a second with more than nine digits. Any other value throws a TypeError.

With a date, the duration is added to the date at midnight, its time part spilling whole days into the date part first, which gives the other end. With a ZonedDateTime, AddZonedDateTime adds the date part in the time zone's wall time and the time part as exact nanoseconds, so a day across a daylight saving change is 23 or 25 hours. Then:

- `round` with a largest unit of a day or more takes the difference between the two ends by that unit and rounds it with `temporal-calendar.zig`'s `round_difference` or `round_date_time_difference`, which carry into the larger units. With a ZonedDateTime and a time largest unit, it rounds the exact difference in nanoseconds.
- `total` in a calendar unit, or in days with a ZonedDateTime, takes the whole steps of that unit from the start and the share of the next step that the end covers, as `total_calendar_difference` computes it, so `P45D` from 2024-01-01 is `1.4827586206896552` months. In a time unit it divides the nanoseconds between the ends.
- `compare` with a ZonedDateTime and a date unit in either duration compares the two ends. Otherwise it counts each duration's years, months and weeks as days from the date, with `date_duration_days`, and compares the two counts of nanoseconds.

```mermaid
flowchart TD
    A[relativeTo] --> B{What is it?}
    B -->|ZonedDateTime, or a bag or string with a time zone| C[An instant and a time zone]
    B -->|PlainDate, PlainDateTime, or a bag or string without one| D[A date]
    B -->|anything else| E[TypeError]
    C --> F[AddZonedDateTime gives the other end]
    D --> G[Add the duration to the date at midnight]
    F --> H[Difference of the two ends by largestUnit]
    G --> H
    H --> I[round_difference, or total_calendar_difference for total]
```

## Strings

`toString` reads `fractionalSecondDigits`, `roundingMode` and `smallestUnit`. `smallestUnit` must be seconds or smaller, and `hour` or `minute` throws `string rounding options cannot have hour or minute smallest unit.`. A precision other than nanoseconds rounds the time without its days, then balances it back up to at least seconds. The string is temporal_rs's: the date units, then `T` and hours, minutes and seconds, with seconds written when every other field is zero, the fraction trimmed of trailing zeros unless a number of digits was asked for, and a leading `-` for a negative Duration. `toJSON` is `toString()`.

`toLocaleString` makes an `Intl.DurationFormat` from its arguments and formats the Duration with it, so it gives English for every locale, as the rest of `Intl` does; node's `toLocaleString("de")` is `1 Tg.` where jsn's is `1 day`. `valueOf` always throws the TypeError that tells you to use `compare`, so `duration + 1` throws.

## Parsing strings

Every Temporal string goes through `temporal-parse.zig`, which follows ixdtf 0.6.5 step by step because the error a malformed string reports depends on the order the parser reads it in. The parser works on bytes: a string is converted to UTF-8, as V8 does, so a character outside ASCII never matches anything.

```mermaid
flowchart TD
    A[String] --> B[ixdtf production: date-time, time, year-month or month-day]
    B --> C{Annotations?}
    C -->|"first bracket has no = before ]"| D[Time zone annotation]
    C -->|key=value| E[Calendar or unknown key]
    D --> E
    E --> F[temporal_rs checks: offset fraction, calendar, duplicates, date present and valid]
    F --> G[The class's own checks, such as an instant needing a time and an offset]
```

ixdtf 0.6.5's cursor reads a byte and then looks at the byte after it, so a few strings behave in ways the grammar does not describe, and jsn keeps them because node does:

- In a `key=value` annotation the byte after the key's first byte is taken as part of the key even when it is `=`, so `[x=bar]` fails with `Invalid annotation key character.`. The same holds for a one-byte value: `[ab=c]` fails with `Invalid annotation value character.`.
- The last byte of a key or a time zone name, the one before `=` or `]`, is never checked.
- A time like `121430` is refused as `Time is ambiguous with MonthDay`, because `1214` at its start reads as a month-day, however much of the string is left over.
- A year-month or month-day with annotations is not checked for bytes after them, so `PlainYearMonth.from("2020-01[UTC]xyz")` works.

## Time zones

A time zone is a named zone or a fixed offset in minutes. Names are looked up case-insensitively in the zone table that `Intl.DateTimeFormat` uses, built from node 26's time zone data. A string that is not an identifier is read as a date-time, then as a time, a year-month and a month-day, and its bracketed zone, else `Z` as UTC, else its minute offset, is the zone, so `"2020-01-01T00:00+01:00"` names `+01:00`. `Temporal.Now. The system's time zone, which `Temporal.Now` uses, is the machine's, as [intl.md](intl.md#the-machines-time-zone) explains, or `UTC` when the machine's has no ID that Temporal knows.

A wall-clock time names no instant in a zone's spring gap and two in its autumn overlap. `possible_epochs` finds them from the zone's offsets a day before and a day after, and `disambiguate` picks one as temporal_rs does: `compatible` and `later` take the later offset's instant in a gap, `compatible` and `earlier` the earlier instant in an overlap, and `reject` throws `Rejecting ambiguous time zones.`. `start_of_day` is midnight, or the end of a gap that swallows midnight. `transition` walks the zone's rules for the next or previous change of offset, and gives none for UTC or a fixed offset. A ZonedDateTime constructed from an identifier takes a name or an offset only (`Invalid TimeZone Identifier` for a date-time string), while every other argument goes through the string reading above.

## Instant

`new Temporal.Instant(ns)` converts its argument with ToBigInt, after ToPrimitive for an object, and needs it to be within 10^8 days of the epoch, or it throws temporal_rs's `Nanoseconds out of range.`. `fromEpochMilliseconds` needs an integral Number that fits in 64 bits (`Expected finite integer.`), and every other way out of the range throws `Instant nanoseconds are not within a valid epoch range.`.

`from`, `compare`, `equals`, `until` and `since` take an Instant or a string. The string needs a date, a time and an offset or `Z`; a leap second reads as 59, and an offset may have seconds and a fraction of up to nine digits. `add` and `subtract` take a Duration whose largest unit is hours or smaller.

`until` and `since` read `largestUnit`, `roundingIncrement`, `roundingMode` and `smallestUnit`, then check them as temporal_rs does: only time units, `smallestUnit` defaults to nanoseconds and `largestUnit` to the larger of seconds and `smallestUnit`, and the increment must divide the unit above. `since` rounds with the opposite mode and negates the result. `round` takes a unit name or an options object; its increment must divide a day.

`toString` reads `fractionalSecondDigits`, `roundingMode`, `smallestUnit` and `timeZone`, rounds as if the time were positive, and writes the date and time in UTC with `Z`, or with a `timeZone` as that zone's local time and its offset rounded to the minute. `toLocaleString` formats with a new `Intl.DateTimeFormat`, in local time like `Date`'s. `valueOf` always throws, so `instant < other` throws.

`Date.prototype.toTemporalInstant()` makes the Instant at the Date's time. For an invalid Date V8 fails while making the BigInt of nanoseconds, and jsn gives the same `The number NaN cannot be converted to a BigInt because it is not an integer`.

`toZonedDateTimeISO` makes the ZonedDateTime at the same instant in the time zone given.

## PlainDate

A PlainDate is an ISO date from -271821-04-19 to 275760-09-13, the days whose noon lies within an Instant's range; outside them it throws `Date is not within ISO date time limits.`. The constructor truncates its three numbers (`Expected finite integer.` for an infinity), reads the calendar, which must be a string (`Calendar must be string.`), and throws `Invalid ISO date.` for a month or day that is not in the calendar, before it checks the limits.

jsn supports the `iso8601` calendar only. node also has the calendars of ICU, such as `gregory`, `japanese` and `hebrew`; a calendar jsn knows to be one of them throws jsn's own RangeError, `jsn supports only the iso8601 calendar in Temporal.`, wherever node would accept it: the constructor, a `calendar` field, a `[u-ca=...]` annotation and `withCalendar`. An unknown name throws node's errors, `Unknown calendar type foo.` from the constructor and `Invalid calendar string` from the others, which also read an ISO string and take its annotation. `calendarId` is always `iso8601`, and `era` and `eraYear` are `undefined`, as they are for ISO dates in node.

`from` takes a PlainDate, an object of fields or a string. An object's `calendar` is read first, then `day`, `month`, `monthCode` and `year` in that order, then the `overflow` option. `day` and `month` must be positive after truncation (`Expected positive integer.`). A month code must be a string of `M`, two digits other than `00` and perhaps `L`, or it throws `Month code out of range.`; a leap month or a month past 12 is `MonthCode was not valid for the current calendar.`, and a month that differs from the code's is `Month does not match monthCode.`. A missing year or day, or a missing month and month code, is the TypeError `Invalid PlainDate fields provided.`. `overflow: "constrain"`, the default, moves a month past 12 to 12 and a day past the month's end to its last day; `"reject"` throws instead, with `Month out of range.` for a month past 12 and `day value is not in a valid range.` for a day. A string is parsed as a date-time without `Z`, and only its date is kept.

`add` and `subtract` add years and months first, keep the day in the month as `overflow` says, then add weeks and days, counting a duration's hours and smaller units as whole days, truncated, so `add({ hours: 25 })` moves one day. A day past the month's end with `"reject"` throws `not a valid ISO date.`, and a result outside the limits throws `Date is not within ISO date time limits.`, except that weeks and days taking the date more than 100000001 days from the epoch throw `epoch days exceed maximum range.`, as temporal_rs checks its epoch days before it builds the date (`EpochDaysOutOfRange` in `temporal-calendar.zig`). `until` and `since` take only date units: `largestUnit` defaults to days or `smallestUnit` if larger. The difference counts whole years, then whole months from the first date with its day perhaps past the month's end, then weeks if they are the largest unit, then days, as temporal_rs's `CalendarDateUntil` does. Rounding to anything but single days nudges the smallest unit between the two dates it lies between, by the fraction of days passed, and carries into the larger units when the rounded date reaches the next one:

```mermaid
flowchart TD
    A[Difference: years, months, weeks, days] --> B{smallestUnit day and increment 1?}
    B -- yes --> Z[Duration]
    B -- no --> C[Truncate the smallest unit to the increment]
    C --> D[Start and end dates: origin plus the truncated value and plus one more increment]
    D --> E[Round by the days passed between start and end, with roundingMode]
    E --> F{Rounded to the end?}
    F -- no --> Z
    F -- yes --> G[Carry: each larger unit up to largestUnit takes one while the end reaches it]
    G --> Z
```

`with` takes an object with no `calendar` or `timeZone` and at least one of the date fields; a `month` or `monthCode` replaces both of the date's. `toString` writes the date and a `[u-ca=iso8601]` annotation when `calendarName` is `always`, or `[!u-ca=iso8601]` when it is `critical`. `toLocaleString` formats the date at midnight UTC in UTC with a new `Intl.DateTimeFormat`, whatever `timeZone` the options give, and throws node's TypeErrors for a `timeStyle` or a time field such as `hour` alone. [toLocaleString](#tolocalestring) explains which fields it writes. `Temporal.Now.plainDateISO` gives today's date in the given time zone, or the host's.

`toPlainDateTime` makes a PlainDateTime at the time given, read as PlainTime's `from` reads one with `overflow` constrained, or at midnight. `toZonedDateTime` takes a time zone, or an object with `timeZone` and `plainTime`, and gives the start of the day in that zone or the instant its `plainTime` names there, as `compatible` disambiguation picks it.

## PlainTime

A PlainTime is a time of day from 00:00 to 23:59:59.999999999. The constructor truncates its six numbers, which default to 0 (`Expected finite integer.` for an infinity), and throws `Invalid time` for any outside its range. `from` takes a PlainTime, an object of fields or a string. An object's `hour`, `microsecond`, `millisecond`, `minute`, `nanosecond` and `second` are read in that alphabetical order, at least one must be there (`Must specify at least one time field.`), and then the `overflow` option is read: `"constrain"`, the default, clamps each field into its range, negative ones to 0, and `"reject"` throws `Invalid time provided`. An object's `calendar` is not read. A string is parsed as a time, with or without a `T`, or as a date-time that has a time; a leap second `:60` counts as `:59`, a calendar annotation is not checked, and `Z` is refused. A string such as `1200` that could also read as a month-day or a year-month throws `Time is ambiguous with MonthDay`.

`add` and `subtract` move the time by the duration's hours and smaller units, wrapping around midnight; its days and larger units are ignored. `until` and `since` take the time units only (`Unit was not part of the time unit group.`), with `hour` as the default largest unit; the increment must divide the smallest unit's next larger unit and be less than it. `round` takes a unit name or an options object whose `smallestUnit` is required; its increment is checked the same way, so 24 hours is refused, and its option errors name `Temporal.PlainDateTime.prototype.round`, as V8's do. Rounding can reach midnight, which wraps to 00:00:00; `round_nanoseconds` returns that count unwrapped, so a date-time can carry it into the next day.

```mermaid
flowchart LR
  A[nanoseconds since midnight] --> B[round to increment times unit]
  B --> C{reached a whole day?}
  C -- PlainTime --> D[wrap to 00:00]
  C -- PlainDateTime --> E[carry into the next day]
```

`with` takes an object with no `calendar` or `timeZone` and at least one time field, which replace this time's. `toString` takes `fractionalSecondDigits`, `roundingMode` and `smallestUnit` as an Instant's does, but `hour` is `smallestUnit must be a valid time unit.`. `toLocaleString` formats the time on 1970-01-01 in UTC with a new `Intl.DateTimeFormat` whose defaults are the time fields, whatever `timeZone` the options give; a `dateStyle` or a date field such as `year` alone throws. `Temporal.Now.plainTimeISO` gives the time now in the given time zone, or the host's.

## PlainDateTime

A PlainDateTime is a PlainDate and a PlainTime together, with no time zone. Its limits are an Instant's range widened by a day less a nanosecond at each end, read as UTC: -271821-04-19T00:00:00.000000001 to +275760-09-13T23:59:59.999999999. A date outside PlainDate's limits throws PlainDate's `Date is not within ISO date time limits.` first, and a date-time on the first day at midnight throws `IsoDateTime not within a valid range.`. The constructor takes the year, month and day, which are required, then six time numbers that default to 0 and a calendar; it throws `Invalid ISO date.`, then `Invalid time`, then the limits.

`from` takes a PlainDateTime, a PlainDate at midnight, an object of fields or a string. An object's `calendar` is read first, then the ten date and time fields in alphabetical order, from `day` to `year`, then `overflow`. An object with none of them throws `PartialDateTime cannot be empty.`; then a missing year, a missing day and a missing month and month code each throw their own TypeError, such as `Required year field is empty.`, checked in that order. The time is kept in range before the date, so `{ minute: 60 }` with `"reject"` throws `Invalid time provided` before a bad day can. A string is parsed as a date-time without `Z` (`UTC designator is not valid for DateTime parsing.`), and a leap second `:60` counts as `:59`.

`add` and `subtract` add the duration's hours and smaller units to the time of day first, carry whole days by floor division into the duration's days, then let the calendar add years, months, weeks and days as PlainDate's `add` does, so `overflow` decides a day past the month's end. `until` and `since` take every unit, with `day` as the default largest unit. `difference_date_time` in `temporal-calendar.zig` is temporal_rs's `DifferenceISODateTime`: the dates' difference, with a day borrowed into the time when the time's sign opposes the date's, or all days moved into the time when the largest unit is a time unit. `round_date_time_difference` rounds it: a calendar smallest unit nudges between two dates, as PlainDate's rounding does, measured in nanoseconds from the origin's time of day; a time smallest unit rounds the time, and when the largest unit is a date unit the rounded time may add a day, which bubbles up into the larger units.

```mermaid
flowchart TD
  A[DifferenceISODateTime: date part and nanoseconds] --> B{smallest nanosecond and increment 1?}
  B -- yes --> Z[Duration]
  B -- no --> C{smallest unit a calendar unit?}
  C -- yes --> D[Nudge between two dates by the nanoseconds passed]
  C -- no --> E[Round the time; whole days join the date part]
  D --> F[Bubble a carry up to largestUnit]
  E --> F
  F --> Z
```

`round` takes a time unit or `day`, whose increment must be 1; a rounded time of 24 hours moves to midnight of the next day, which is then checked against the limits. `toString` rounds the same way before it writes, so rounding up the last nanosecond of the range throws `IsoDateTime not within a valid range.`; its option errors name `Temporal.DateTime.prototype.toString`, as V8's do. `with` takes an object with no `calendar` or `timeZone`, merges the date fields as PlainDate's `with` does and the time fields over this time, and throws `Must specify at least one calendar field.` for none. `withPlainTime` replaces the time, or sets midnight. `toLocaleString` formats the date-time as UTC in UTC with a new `Intl.DateTimeFormat` whose defaults are a date and a time, whatever `timeZone` the options give, and drops a `timeZoneName`. `toZonedDateTime` takes a time zone and reads `disambiguation`. `Temporal.Now.plainDateTimeISO` gives the date and time now in the given time zone, or the host's.

## PlainYearMonth

`Temporal.PlainYearMonth` is a month of an ISO year. `from` with fields reads `calendar`, then `month`, `monthCode` and `year` through PlainDate's field reader, then `overflow`; a missing year or month is a TypeError, a month past 12 is constrained or rejected, and the result takes day 1. A year-month must lie between April -271821 and September 275760, `Exceeded valid range.` otherwise, which is a wider range than a date's: `new Temporal.PlainYearMonth(-271821, 4)` is allowed though its first day is outside the date limits.

`add`, `subtract`, `until` and `since` work on the year-month's first day, so they throw `Date is not within ISO date time limits.` when that day is outside the date limits, as node does. `add` and `subtract` read `overflow` before refusing a duration with weeks, days or time units. `until` and `since` take only years and months, default to years and months, and round through the same `round_difference` that PlainDate uses. `toPlainDate` reads only `day` from its argument and constrains it.

```mermaid
flowchart LR
  item["from(item)"] --> kind{item}
  kind -->|PlainYearMonth| copy[copy its date]
  kind -->|other object| fields["read calendar, month, monthCode, year, then overflow"]
  kind -->|string| parse[parse a year-month string]
  kind -->|anything else| error[TypeError]
  fields --> regulate["regulate month, day 1"]
  parse --> limits
  regulate --> limits{"within April -271821 to September 275760?"}
  limits -->|yes| made[PlainYearMonth]
  limits -->|no| range[RangeError]
```

## PlainMonthDay

`Temporal.PlainMonthDay` is a day of an ISO month. `from` with fields reads `calendar`, then `day`, `month`, `monthCode` and `year`, then `overflow`. A missing day is checked before a missing month. A given year only checks the day: temporal_rs reads it as a 32-bit integer that saturates, and the day is checked against 1972 when that year is a leap year and against 1971 otherwise, so `{ month: 2, day: 29, year: 2023 }` is `02-28` or a RangeError with `overflow: "reject"`. The year is never range-checked and never stored: the result's reference year is always 1972. `with` treats `year` as a field and merges the month code and day from the month-day.

The constructor keeps the reference year it is given and checks the whole date against the date limits. Called without `new`, it throws V8's message for PlainYearMonth, `Method invoked on an object that is not Temporal.PlainYearMonth.`, as node does. `toPlainDate` reads only `year` and constrains `02-29` to `02-28` in a common year. `toString` writes `MM-DD`, or the whole reference date and its annotation when `calendarName` is `always` or `critical`.

### toLocaleString

Every type writes itself with an `Intl.DateTimeFormat` made from its arguments, but only with the fields it has. `temporal_string` in `intl-date-time-format.zig` does that as V8 does, in its `GetSkeletonForPatternKind`. It takes the skeleton of the format's pattern, keeps the letters of the fields that the options named and the type has, and asks the pattern generator for the pattern of what is left:

- **The options name none of the type's fields.** The type's own fields are added, such as the year, month and day of a PlainDate. But when the options name a field that only another type has, such as `hour` for a PlainDate, it throws `Invalid argument for Temporal [object Temporal.PlainDate]`.
- **An `era`.** V8 counts it as a field of every type with a date but PlainMonthDay, so an `era` alone writes `AD` and nothing else, and a PlainDate takes an `era` beside an `hour`.
- **A `dateStyle` or `timeStyle`.** The fields the type lacks are taken out of the style's skeleton.

node formats a PlainYearMonth or PlainMonthDay with the `iso8601` calendar, which the `Intl.DateTimeFormat` must use too, so jsn does the same in `locale_string_of_calendar_date` in `temporal-plain-year-month.zig`. It makes a new `Intl.DateTimeFormat` with the date fields as defaults and throws `Invalid option : timeStyle` for a `timeStyle`. Then it throws `Mismatched calendars.` unless the format's calendar, from the `calendar` option or the `-u-ca-` keyword, is `iso8601`, so `toLocaleString()` with no options throws, as in node. It writes the date at midnight UTC in UTC, so `2024-03` and `{ dateStyle: "full" }` gives `2024 March` for a year-month, and `03-05` and `March 5` for a month-day.

## ZonedDateTime

A ZonedDateTime is an Instant and a time zone, shown as that zone's wall-clock date and time. Every getter and `toPlain*` method works on `local_of(zone, epoch)`, the epoch plus the zone's offset at it; `offset` writes that offset exactly, with seconds when it has them, such as London's `-00:01:15` in 1800, while `toString` rounds it to the minute.

`from` takes a ZonedDateTime, an object with a `timeZone`, or a string with a bracketed zone. An object's `calendar` is read first, then its fields in alphabetical order, `offset` and `timeZone` among them, then `disambiguation`, `offset` and `overflow`; a string's options are read after it is parsed. Both go through `interpret`, temporal_rs's InterpretISODateTimeOffset:

```mermaid
flowchart TD
  A[wall-clock date and time, written offset, zone] --> B{time given?}
  B -- no --> S[start of the day]
  B -- yes --> C{no offset, or offset option ignore?}
  C -- yes --> D[disambiguate the wall-clock time]
  C -- no --> E{written Z, or offset option use?}
  E -- yes --> F[local time minus the offset, checked against the range]
  E -- no --> G{a candidate instant has the offset?}
  G -- yes --> H[that candidate]
  G -- no --> I{offset option reject?}
  I -- yes --> J[Offsets could not be determined without disambiguation]
  I -- no --> D
```

The offset option defaults to `reject` in `from` and to `prefer` in `with`, which merges the fields given over this wall-clock time and keeps this offset when it still fits. A string whose offset has no seconds matches a candidate whose offset rounds to it, as `match_minutes` does in temporal_rs, so `1800-01-01T00:00-00:01[Europe/London]` is London's `-00:01:15`.

`add` and `subtract` move the instant by a duration of time alone. A duration with a date part adds it to the wall-clock date at the same time of day, which must stay within PlainDateTime's limits (`Intermediate ISO datetime was not within a valid range.`), finds that wall-clock time's instant with `compatible` and then adds the time, so a day across a change to summer time is 23 hours. `until` and `since` with a time largest unit, the default, measure the instants. With a date largest unit both must have the same zone (`Timezones must be the same if unit is a day unit.`); `difference_zoned` takes the calendar difference of the wall-clock dates, stepping the end date back a day or two until the time left has the difference's sign, and `round_difference` rounds it with `round_date_time_difference` in `temporal-calendar.zig`, given the zone as a `Zone` that turns a wall-clock date and time into an instant, so a rounded day is the zone's day and not 24 hours. `round` to a time unit rounds the wall-clock time and keeps the offset when it fits; to `day` it rounds the time since the start of the day against that day's length.

`toString` rounds the instant as if it were positive, then writes the wall-clock time at the offset the rounded instant has, the offset unless `offset` is `never`, the zone in brackets, with `!` for `timeZoneName: "critical"` or none for `"never"`, and the calendar as `calendarName` asks. `toLocaleString` makes an `Intl.DateTimeFormat` in this time zone through `create_in` in `intl-date-time-format.zig`, which refuses a `timeZone` option with `Invalid time zone specified:` and adds a short zone name to the default date and time. `getTimeZoneTransition` takes `"next"`, `"previous"` or an object with `direction`, and gives null for a zone with no transitions. `equals` needs the same instant and the same zone, and `valueOf` throws.

## How it was checked

Random durations, options and strings, thousands of each, were run through node 26 and jsn: `round`, `total`, `toString`, `from`, `with`, `add`, `subtract`, `compare` and the constructor near every limit give node's results and node's errors. PlainDate's constructor, `from`, the getters, `add`, `until` and `since` with every unit, increment and rounding mode, and `with` were compared with node in the same way, with the calendar arithmetic tested on its own in `temporal-calendar.test.zig`. PlainTime's constructor, `from`, `add`, `until`, `since`, `round`, `with` and `toString` were compared the same way, and so were PlainDateTime's `until` and `since` with every pair of units and three rounding modes, `round` with every unit and seven increments, and the constructor and `from` at both limits. PlainYearMonth's and PlainMonthDay's constructors, `from`, `with`, arithmetic, differences and `toPlainDate` were compared with node at both limits and around the leap day. ZonedDateTime's constructor, `from` with every offset and disambiguation option across London's gap and overlap, the getters, `with`, arithmetic, differences with rounding, `round`, transitions and strings were compared with node in named zones, offsets and UTC, near both ends of the range. The same was done for Instants near both ends of the range with every option, and for random strings built from date, time, offset and annotation pieces as instants and as `timeZone` options. `examples/builtins/temporal` holds the smoke test's examples, which [test-builtins-temporal.sh](../scripts/test-builtins-temporal.md) compares with node on every run.
