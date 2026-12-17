// Temporal.ZonedDateTime and the conversions to it: exact times shown in a time zone, the
// getters, daylight saving gaps and overlaps, arithmetic that keeps the wall clock, differences
// that count the zone's days, rounding, transitions, strings and their errors.

function attempt(label, action) {
  try {
    console.log(label, String(action()));
  } catch (error) {
    console.log(label, error.name, error.message);
  }
}

const london = new Temporal.ZonedDateTime(1711845000000000000n, "Europe/London");
console.log(london.toString(), london.toJSON(), Object.prototype.toString.call(london));
console.log(london.timeZoneId, london.calendarId, london.year, london.month, london.monthCode, london.day);
console.log(london.hour, london.minute, london.second, london.millisecond, london.microsecond, london.nanosecond);
console.log(london.epochMilliseconds, london.epochNanoseconds, london.offset, london.offsetNanoseconds);
console.log(london.dayOfWeek, london.dayOfYear, london.weekOfYear, london.yearOfWeek, london.hoursInDay);
console.log(london.daysInWeek, london.daysInMonth, london.daysInYear, london.monthsInYear, london.inLeapYear);
console.log(Temporal.ZonedDateTime.length, new Temporal.ZonedDateTime(0n, "+05:30").toString());
console.log(new Temporal.ZonedDateTime(-5364662400000000000n, "Europe/London").offset);

const Zoned = Temporal.ZonedDateTime;
console.log(Zoned.from("2024-03-31T01:30[Europe/London]").toString());
console.log(Zoned.from("2024-10-27T01:30[Europe/London]", { disambiguation: "later" }).toString());
console.log(Zoned.from("2024-10-27T01:30+01:00[Europe/London]").toString(), Zoned.from("2024-01-01[Asia/Tokyo]").toString());
console.log(Zoned.from({ year: 2024, month: 3, day: 31, hour: 1, minute: 30, timeZone: "Europe/London" }).toString());
console.log(Zoned.from("2024-01-01T00:00+01:00[Europe/London]", { offset: "use" }).toString());
console.log(Zoned.from("2024-01-01T00:00+01:00[Europe/London]", { offset: "ignore" }).toString());
attempt("reject offset:", () => Zoned.from("2024-01-01T00:00+01:00[Europe/London]"));
attempt("reject gap:", () => Zoned.from("2024-03-31T01:30[Europe/London]", { disambiguation: "reject" }));
attempt("no zone:", () => Zoned.from({ year: 2024, month: 1, day: 1 }));
attempt("bad argument:", () => Zoned.from(5));
console.log(Zoned.compare(london, "2024-03-31T00:00Z[UTC]"), london.equals(london.withTimeZone("UTC")));

console.log(london.with({ hour: 1 }).toString(), london.with({ day: 1, offset: "+05:00" }).toString());
console.log(london.withPlainTime("12:00").toString(), london.withPlainTime().toString());
console.log(london.withTimeZone("Asia/Tokyo").toString(), london.startOfDay().toString());
attempt("with nothing:", () => london.with({}));
attempt("with zone:", () => london.with({ timeZone: "UTC" }));

console.log(london.add({ days: 1 }).toString(), london.add({ hours: 24 }).toString());
console.log(london.subtract({ months: 1, hours: 1 }).toString(), london.add("P1Y2M3DT4H").toString());
const later = Zoned.from("2024-11-03T09:15:30.5+00:00[Europe/London]");
console.log(london.until(later).toString(), london.since(later).toString());
console.log(london.until(later, { largestUnit: "year" }).toString(), london.until(later, { largestUnit: "day" }).toString());
console.log(london.until(later, { largestUnit: "month", smallestUnit: "day", roundingMode: "halfExpand" }).toString());
console.log(later.since(london, { smallestUnit: "minute", roundingIncrement: 15 }).toString());
attempt("other zone:", () => london.until(later.withTimeZone("UTC"), { largestUnit: "day" }));

console.log(london.round("hour").toString(), london.round({ smallestUnit: "day" }).toString());
console.log(later.round({ smallestUnit: "minute", roundingIncrement: 30, roundingMode: "ceil" }).toString());
console.log(london.getTimeZoneTransition("next").toString(), london.getTimeZoneTransition({ direction: "previous" }).toString());
console.log(london.withTimeZone("UTC").getTimeZoneTransition("next"));

console.log(london.toString({ smallestUnit: "second", offset: "never", timeZoneName: "critical" }));
console.log(london.toString({ fractionalSecondDigits: 3, calendarName: "always" }), london.toString({ timeZoneName: "never" }));
console.log(london.toLocaleString("en-US"), london.toLocaleString("en-US", { dateStyle: "full", timeStyle: "long" }));
attempt("valueOf:", () => london + 1);

console.log(london.toInstant().toString(), london.toPlainDate().toString(), london.toPlainTime().toString());
console.log(london.toPlainDateTime().toString(), Temporal.PlainDate.from("2024-03-31").toZonedDateTime("Europe/London").toString());
console.log(Temporal.PlainDate.from("2024-03-31").toZonedDateTime({ timeZone: "Europe/London", plainTime: "01:30" }).toString());
console.log(Temporal.PlainDateTime.from("2024-10-27T01:30").toZonedDateTime("Europe/London", { disambiguation: "earlier" }).toString());
console.log(Temporal.Instant.from("2024-01-01T00:00Z").toZonedDateTimeISO("America/New_York").toString());
console.log(Temporal.Now.zonedDateTimeISO("UTC") instanceof Temporal.ZonedDateTime, Temporal.PlainTime.from(london).toString());
