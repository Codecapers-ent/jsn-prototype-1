// Temporal.PlainMonthDay and PlainDate.prototype.toPlainMonthDay: making month-days from
// numbers, fields and strings, the leap day checked against a given year, with(),
// toPlainDate in a leap and a common year, strings, and the errors for bad fields.

function attempt(label, action) {
  try {
    console.log(label, String(action()));
  } catch (error) {
    console.log(label, error.name, error.message);
  }
}

const leap = Temporal.PlainMonthDay.from("02-29");
console.log(leap.toString(), leap.toJSON(), Object.prototype.toString.call(leap), Temporal.PlainMonthDay.length);
console.log(leap.monthCode, leap.day, leap.calendarId, leap.toString({ calendarName: "always" }));
console.log(new Temporal.PlainMonthDay(12, 25).toString(), Temporal.PlainMonthDay.from("2024-07-04").toString());
console.log(Temporal.PlainMonthDay.from({ month: 2, day: 30 }).toString(), Temporal.PlainMonthDay.from({ month: 2, day: 29, year: 2023 }).toString());
console.log(Temporal.PlainMonthDay.from({ monthCode: "M03", day: 1 }).toString(), Temporal.PlainDate.from("2024-03-09").toPlainMonthDay().toString());
console.log(leap.equals("02-29"), leap.equals(new Temporal.PlainMonthDay(2, 29, "iso8601", 2000)));
console.log(leap.with({ day: 1 }).toString(), leap.with({ year: 2023 }).toString(), leap.with({ monthCode: "M04" }).toString());
console.log(leap.toPlainDate({ year: 2023 }).toString(), leap.toPlainDate({ year: 2024 }).toString());

attempt("no such day", () => new Temporal.PlainMonthDay(2, 30));
attempt("common year", () => new Temporal.PlainMonthDay(2, 29, "iso8601", 2023));
attempt("reject", () => Temporal.PlainMonthDay.from({ month: 2, day: 29, year: 2023 }, { overflow: "reject" }));
attempt("no day", () => Temporal.PlainMonthDay.from({ month: 1 }));
attempt("no month", () => Temporal.PlainMonthDay.from({ day: 1 }));
attempt("leap day string", () => Temporal.PlainMonthDay.from("2023-02-29"));
attempt("empty with", () => leap.with({}));
attempt("no year", () => leap.toPlainDate({}));
attempt("past the end", () => leap.toPlainDate({ year: 275761 }));
attempt("valueOf", () => leap.valueOf());
// toLocaleString needs the month-day's own calendar, iso8601, and leaves out the year.
console.log(leap.toLocaleString("en", { calendar: "iso8601" }), leap.toLocaleString("en-u-ca-iso8601", { dateStyle: "medium" }));
attempt("Gregorian calendar", () => leap.toLocaleString("en"));
attempt("year alone", () => leap.toLocaleString("en", { calendar: "iso8601", year: "numeric" }));
attempt("not a month-day", () => Temporal.PlainMonthDay.from(5));
attempt("without new", () => Temporal.PlainMonthDay(1, 1));
