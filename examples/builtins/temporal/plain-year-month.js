// Temporal.PlainYearMonth and PlainDate.prototype.toPlainYearMonth: making year-months from
// numbers, fields and strings, the calendar getters, adding years and months, differences,
// with(), toPlainDate and strings, and the errors for bad fields, units and limits.

function attempt(label, action) {
  try {
    console.log(label, String(action()));
  } catch (error) {
    console.log(label, error.name, error.message);
  }
}

const month = Temporal.PlainYearMonth.from("2024-02");
console.log(month.toString(), month.toJSON(), Object.prototype.toString.call(month), Temporal.PlainYearMonth.length);
console.log(month.year, month.month, month.monthCode, month.daysInMonth, month.daysInYear, month.monthsInYear, month.inLeapYear);
console.log(month.calendarId, month.era, month.eraYear);
console.log(new Temporal.PlainYearMonth(2024, 2, "iso8601", 15).toString({ calendarName: "always" }));
console.log(Temporal.PlainYearMonth.from({ year: 2024, month: 13 }).toString(), Temporal.PlainYearMonth.from({ year: 2024, monthCode: "M05" }).toString());
console.log(Temporal.PlainYearMonth.from("2024-02-15").toString(), Temporal.PlainDate.from("2024-03-09").toPlainYearMonth().toString());
console.log(Temporal.PlainYearMonth.compare(month, "2024-03"), month.equals("2024-02"));
console.log(month.with({ month: 5 }).toString(), month.add("P1Y1M").toString(), month.subtract({ months: 3 }).toString());
console.log(month.until("2026-07").toString(), month.since("2026-07", { largestUnit: "month" }).toString());
console.log(month.until("2026-07", { smallestUnit: "year", roundingMode: "ceil" }).toString());
console.log(month.toPlainDate({ day: 31 }).toString(), month.toString({ calendarName: "critical" }));

attempt("bad month", () => new Temporal.PlainYearMonth(2024, 13));
attempt("past the end", () => new Temporal.PlainYearMonth(275760, 10));
attempt("reject", () => Temporal.PlainYearMonth.from({ year: 2024, month: 13 }, { overflow: "reject" }));
attempt("no year", () => Temporal.PlainYearMonth.from({ month: 1 }));
attempt("no month", () => Temporal.PlainYearMonth.from({ year: 1 }));
attempt("before the start", () => Temporal.PlainYearMonth.from({ year: -271821, month: 3 }));
attempt("days", () => month.add("P1M1D"));
attempt("first month", () => Temporal.PlainYearMonth.from("-271821-05").subtract("P1M"));
attempt("day unit", () => month.until("2026-07", { largestUnit: "day" }));
attempt("hour unit", () => month.until("2026-07", { smallestUnit: "hour" }));
attempt("empty with", () => month.with({}));
attempt("no day", () => month.toPlainDate({}));
attempt("valueOf", () => month.valueOf());
// toLocaleString needs the year-month's own calendar, iso8601, and leaves out the day.
console.log(month.toLocaleString("en", { calendar: "iso8601" }), month.toLocaleString("en-u-ca-iso8601", { dateStyle: "full" }));
attempt("Gregorian calendar", () => month.toLocaleString("en"));
attempt("day alone", () => month.toLocaleString("en", { calendar: "iso8601", day: "numeric" }));
attempt("not a year-month", () => Temporal.PlainYearMonth.from(5));
