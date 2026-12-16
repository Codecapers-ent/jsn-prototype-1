// Temporal.Instant, Temporal.Now and Date.prototype.toTemporalInstant: making instants from
// BigInts, milliseconds and strings, arithmetic, differences, rounding and strings.

function attempt(label, action) {
  try {
    console.log(label, String(action()));
  } catch (error) {
    console.log(label, error.name, error.message);
  }
}

const launch = Temporal.Instant.from("1969-07-20T20:17:40.123456789Z");
console.log(launch.toString(), launch.epochMilliseconds, launch.epochNanoseconds);
console.log(new Temporal.Instant(1_000_000_000_000_000_000n).toString());
console.log(Temporal.Instant.fromEpochMilliseconds(1e12).toString({ timeZone: "Asia/Kolkata" }));
console.log(Temporal.Instant.from("2020-01-01T00:00:00+05:30[Asia/Kolkata]").toJSON());
console.log(Temporal.Instant.from("2016-12-31T23:59:60Z").toString());
console.log(new Date(Date.UTC(2000, 0, 1)).toTemporalInstant().toString());

const later = launch.add({ hours: 5, minutes: 30, nanoseconds: 11 });
console.log(later.toString({ smallestUnit: "second" }), Temporal.Instant.compare(launch, later), launch.equals(later));
console.log(launch.until(later).toString(), launch.until(later, { largestUnit: "hour" }).toString());
console.log(later.since(launch, { smallestUnit: "minute", roundingMode: "ceil" }).toString());
console.log(launch.round("second").toString(), launch.round({ smallestUnit: "minute", roundingIncrement: 15 }).toString());
console.log(launch.toString({ fractionalSecondDigits: 2, timeZone: "America/New_York" }));
console.log(launch.toLocaleString("en-US", { timeZone: "UTC" }));
console.log(typeof Temporal.Now.instant().epochNanoseconds, typeof Temporal.Now.timeZoneId());

attempt("range", () => new Temporal.Instant(8_640_000_000_000_000_000_001n));
attempt("fraction", () => Temporal.Instant.fromEpochMilliseconds(1.5));
attempt("no offset", () => Temporal.Instant.from("2020-01-01T00:00"));
attempt("date unit", () => launch.add({ days: 1 }));
attempt("round", () => launch.round({ smallestUnit: "hour", roundingIncrement: 5 }));
attempt("compare", () => launch < later);
attempt("invalid date", () => new Date(NaN).toTemporalInstant());
attempt("time zone", () => launch.toString({ timeZone: "Mars/Olympus" }));
