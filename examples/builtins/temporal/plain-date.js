// Temporal.PlainDate and Temporal.Now.plainDateISO: making dates from numbers, fields and
// strings, the calendar getters, arithmetic, differences with rounding, with() and strings.

function attempt(label, action) {
  try {
    console.log(label, String(action()));
  } catch (error) {
    console.log(label, error.name, error.message);
  }
}

const leap = new Temporal.PlainDate(2024, 2, 29);
console.log(leap.toString(), leap.toJSON(), Object.prototype.toString.call(leap));
console.log(Temporal.PlainDate.from({ year: 2024, month: 2, day: 31 }).toString());
console.log(Temporal.PlainDate.from({ year: 2024, monthCode: "M07", day: 4 }).toString());
console.log(Temporal.PlainDate.from("2024-01-05T10:00[Europe/Paris][u-ca=iso8601]").toString());
console.log(new Temporal.PlainDate(-5, 1, 1).toString(), new Temporal.PlainDate(10000, 1, 1).toString());

const end = Temporal.PlainDate.from("2024-12-30");
console.log(end.year, end.month, end.monthCode, end.day, end.calendarId, end.era, end.eraYear);
console.log(end.dayOfWeek, end.dayOfYear, end.weekOfYear, end.yearOfWeek, end.daysInWeek);
console.log(end.daysInMonth, end.daysInYear, end.monthsInYear, end.inLeapYear);
const newYear = Temporal.PlainDate.from("2021-01-01");
console.log(newYear.weekOfYear, newYear.yearOfWeek, newYear.dayOfWeek);

const start = Temporal.PlainDate.from("2024-01-31");
console.log(start.add({ months: 1 }).toString(), start.add("P1Y2M3W4D").toString(), start.add({ hours: 25 }).toString());
console.log(start.subtract({ years: 1, days: 3 }).toString(), start.subtract({ hours: 1 }).toString());
const later = Temporal.PlainDate.from("2025-03-20");
console.log(start.until(later).toString(), start.until(later, { largestUnit: "year" }).toString());
console.log(start.until(later, { largestUnit: "month" }).toString(), start.until(later, { largestUnit: "week" }).toString());
console.log(start.until(later, { smallestUnit: "month", roundingMode: "halfExpand" }).toString());
console.log(start.until(later, { smallestUnit: "week", roundingMode: "ceil" }).toString());
console.log(start.since(later, { smallestUnit: "week", roundingMode: "ceil" }).toString());
console.log(start.until(later, { smallestUnit: "day", roundingIncrement: 5 }).toString());
console.log(Temporal.PlainDate.from("2024-01-01").until("2024-12-15", { largestUnit: "year", smallestUnit: "month", roundingMode: "ceil" }).toString());
console.log(Temporal.PlainDate.from("2020-02-29").until("2024-02-28", { largestUnit: "year" }).toString());
console.log(Temporal.PlainDate.compare("2024-01-01", { year: 2024, month: 1, day: 2 }), start.equals("2024-01-31"));

console.log(end.with({ month: 2, day: 31 }).toString(), end.with({ monthCode: "M03" }).toString(), end.with({ year: 2023 }).toString());
console.log(end.withCalendar("iso8601").toString(), end.withCalendar("2020-01-01[u-ca=iso8601]").toString());
console.log(end.toString({ calendarName: "always" }), end.toString({ calendarName: "critical" }), end.toString({ calendarName: "never" }));
console.log(end.toLocaleString("en-US"), end.toLocaleString("en-US", { timeZone: "Asia/Tokyo" }), end.toLocaleString("en-US", { month: "long" }));
console.log(Temporal.Now.plainDateISO("UTC") instanceof Temporal.PlainDate, typeof Temporal.Now.plainDateISO().year);

attempt("invalid", () => new Temporal.PlainDate(2024, 2, 30));
attempt("limits", () => new Temporal.PlainDate(275760, 9, 14));
attempt("infinite", () => new Temporal.PlainDate(Infinity, 1, 1));
attempt("calendar type", () => new Temporal.PlainDate(2024, 1, 1, 5));
attempt("unknown calendar", () => new Temporal.PlainDate(2024, 1, 1, "foo"));
attempt("no new", () => Temporal.PlainDate(2024, 1, 1));
attempt("reject", () => Temporal.PlainDate.from({ year: 2024, month: 2, day: 30 }, { overflow: "reject" }));
attempt("overflow", () => Temporal.PlainDate.from("2024-01-05", { overflow: "x" }));
attempt("month code", () => Temporal.PlainDate.from({ year: 2024, monthCode: "M13", day: 3 }));
attempt("month code form", () => Temporal.PlainDate.from({ year: 2024, monthCode: "M1", day: 3 }));
attempt("mismatch", () => Temporal.PlainDate.from({ year: 2024, monthCode: "M02", month: 3, day: 3 }));
attempt("missing", () => Temporal.PlainDate.from({ year: 2024, day: 3 }));
attempt("zero month", () => Temporal.PlainDate.from({ year: 2024, month: 0, day: 1 }));
attempt("utc", () => Temporal.PlainDate.from("2024-01-05T10:00Z"));
attempt("bad day", () => Temporal.PlainDate.from("2024-02-30"));
attempt("type", () => Temporal.PlainDate.from(5));
attempt("add reject", () => start.add({ months: 1 }, { overflow: "reject" }));
attempt("add range", () => new Temporal.PlainDate(275760, 9, 13).add({ days: 1 }));
attempt("time unit", () => start.until(later, { smallestUnit: "hour" }));
attempt("units", () => start.until(later, { largestUnit: "day", smallestUnit: "month" }));
attempt("empty with", () => end.with({}));
attempt("string with", () => end.with("2024-01-01"));
attempt("calendar with", () => end.with({ calendar: "iso8601" }));
attempt("no calendar", () => end.withCalendar());
attempt("bad calendar", () => end.withCalendar("foo"));
attempt("calendar name", () => end.toString({ calendarName: "x" }));
attempt("hour", () => end.toLocaleString("en-US", { hour: "numeric" }));
attempt("value", () => end.valueOf());
attempt("receiver", () => Temporal.PlainDate.prototype.toString.call({}));
attempt("time zone", () => Temporal.Now.plainDateISO("Mars"));
