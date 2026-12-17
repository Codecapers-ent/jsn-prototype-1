// Temporal.PlainDateTime, PlainDate.prototype.toPlainDateTime and Temporal.Now.plainDateTimeISO:
// making date-times from numbers, fields and strings, the getters, arithmetic that carries
// across midnight, differences in every unit, rounding, with() and strings.

function attempt(label, action) {
  try {
    console.log(label, String(action()));
  } catch (error) {
    console.log(label, error.name, error.message);
  }
}

const moment = new Temporal.PlainDateTime(2024, 1, 31, 13, 45, 10, 123, 456, 789);
console.log(moment.toString(), moment.toJSON(), Object.prototype.toString.call(moment));
console.log(moment.year, moment.month, moment.monthCode, moment.day, moment.hour, moment.minute, moment.second);
console.log(moment.millisecond, moment.microsecond, moment.nanosecond, moment.dayOfWeek, moment.dayOfYear, moment.weekOfYear);
console.log(Temporal.PlainDateTime.length, new Temporal.PlainDateTime(2024, 1, 1).toString());
console.log(Temporal.PlainDateTime.from({ year: 2024, month: 2, day: 30, hour: 25 }).toString());
console.log(Temporal.PlainDateTime.from("2024-01-01T10:00:60").toString(), Temporal.PlainDateTime.from("2024-01-01").toString());
console.log(Temporal.PlainDate.from("2024-05-05").toPlainDateTime("10:00").toString());
console.log(Temporal.PlainDateTime.from(Temporal.PlainDate.from("2024-05-05")).toString());

const other = Temporal.PlainDateTime.from("2021-07-04T23:59:59.999999999");
console.log(moment.add({ hours: 12 }).toString(), moment.add("P1M").toString());
console.log(moment.subtract({ months: 1, minutes: 50 }).toString(), moment.subtract({ hours: 100000 }).toString());
console.log(moment.until(other).toString(), moment.since(other).toString());
console.log(moment.until(other, { largestUnit: "year" }).toString(), moment.until(other, { largestUnit: "minute" }).toString());
console.log(moment.since(other, { largestUnit: "year", smallestUnit: "hour", roundingMode: "halfExpand" }).toString());
console.log(moment.until(other, { largestUnit: "month", smallestUnit: "week", roundingMode: "ceil" }).toString());
console.log(moment.round("hour").toString(), moment.round({ smallestUnit: "day" }).toString());
console.log(other.round({ smallestUnit: "minute", roundingIncrement: 30 }).toString());
console.log(moment.with({ day: 15, hour: 2 }).toString(), moment.with({ monthCode: "M02", second: 61 }).toString());
console.log(moment.withPlainTime().toString(), moment.withPlainTime("05:06").toString());
console.log(moment.toPlainDate().toString(), moment.toPlainTime().toString());
console.log(moment.toString({ smallestUnit: "minute" }), moment.toString({ calendarName: "always", fractionalSecondDigits: 2 }));
console.log(other.toString({ smallestUnit: "second", roundingMode: "ceil" }));
console.log(moment.toLocaleString(), moment.toLocaleString("en-US", { dateStyle: "full", timeZone: "Asia/Tokyo" }));
console.log(Temporal.PlainDateTime.compare(moment, other), moment.equals("2024-01-31T13:45:10.123456789"));
console.log(Temporal.Now.plainDateTimeISO("UTC") instanceof Temporal.PlainDateTime);

attempt("bad date", () => new Temporal.PlainDateTime(2024, 13, 1));
attempt("bad time", () => new Temporal.PlainDateTime(2024, 1, 1, 24));
attempt("past the end", () => new Temporal.PlainDateTime(275760, 9, 14));
attempt("first day", () => new Temporal.PlainDateTime(-271821, 4, 19));
attempt("no day", () => Temporal.PlainDateTime.from({ year: 2024 }));
attempt("no month", () => Temporal.PlainDateTime.from({ year: 2024, day: 1 }));
attempt("empty", () => Temporal.PlainDateTime.from({}));
attempt("number", () => Temporal.PlainDateTime.from(3));
attempt("utc", () => Temporal.PlainDateTime.from("2024-01-01T00:00Z"));
attempt("reject", () => Temporal.PlainDateTime.from({ year: 2024, month: 2, day: 30 }, { overflow: "reject" }));
attempt("with empty", () => moment.with({}));
attempt("with date-time", () => moment.with(moment));
attempt("round two days", () => moment.round({ smallestUnit: "day", roundingIncrement: 2 }));
attempt("round month", () => moment.round("month"));
attempt("hour string", () => moment.toString({ smallestUnit: "hour" }));
attempt("calendar name", () => moment.toString({ calendarName: "sometimes" }));
attempt("units", () => moment.until(other, { smallestUnit: "year", largestUnit: "day" }));
attempt("below the start", () => new Temporal.PlainDateTime(-271821, 4, 19, 0, 0, 0, 0, 0, 1).subtract({ nanoseconds: 1 }));
attempt("valueOf", () => moment.valueOf());
attempt("receiver", () => Temporal.PlainDateTime.prototype.hour);
attempt("now zone", () => Temporal.Now.plainDateTimeISO("Mars"));
