// Temporal.PlainTime and Temporal.Now.plainTimeISO: making times from numbers, fields and
// strings, the getters, arithmetic that wraps around midnight, differences, rounding, with()
// and strings.

function attempt(label, action) {
  try {
    console.log(label, String(action()));
  } catch (error) {
    console.log(label, error.name, error.message);
  }
}

const time = new Temporal.PlainTime(13, 45, 10, 123, 456, 789);
console.log(time.toString(), time.toJSON(), Object.prototype.toString.call(time));
console.log(time.hour, time.minute, time.second, time.millisecond, time.microsecond, time.nanosecond);
console.log(new Temporal.PlainTime().toString(), Temporal.PlainTime.length);
console.log(Temporal.PlainTime.from({ hour: 25, minute: -3, second: 61 }).toString());
console.log(Temporal.PlainTime.from("T12:34:56.5").toString(), Temporal.PlainTime.from("2020-01-01T10:00:60").toString());
console.log(Temporal.PlainTime.from("12:00[u-ca=hebrew]").toString());

const early = Temporal.PlainTime.from("01:02:03");
console.log(time.add({ hours: 12 }).toString(), time.add({ days: 1, hours: 1 }).toString());
console.log(time.subtract("PT14H").toString(), time.add({ years: 1 }).toString());
console.log(time.until(early).toString(), time.since(early).toString());
console.log(time.until(early, { largestUnit: "minute" }).toString());
console.log(time.until(early, { smallestUnit: "minute", roundingMode: "halfExpand" }).toString());
console.log(time.since(early, { smallestUnit: "second", roundingIncrement: 30, roundingMode: "ceil" }).toString());
console.log(time.round("hour").toString(), time.round({ smallestUnit: "minute", roundingIncrement: 15 }).toString());
console.log(new Temporal.PlainTime(23, 59, 59, 999).round("second").toString());
console.log(time.with({ hour: 1 }).toString(), time.with({ hour: 30 }).toString());
console.log(time.equals("13:45:10.123456789"), Temporal.PlainTime.compare(time, early), Temporal.PlainTime.compare("01:02:03", early));
console.log(time.toString({ smallestUnit: "minute" }), time.toString({ fractionalSecondDigits: 2 }));
console.log(time.toString({ smallestUnit: "second", roundingMode: "ceil" }), time.toString({ fractionalSecondDigits: 0 }));
console.log(time.toLocaleString("en-US"), time.toLocaleString("en-US", { hour: "numeric" }));
console.log(time.toLocaleString("en-US", { timeStyle: "short" }), time.toLocaleString("en-US", { timeZone: "Asia/Tokyo" }));
console.log(time.toLocaleString("en-US", { era: "short", timeZoneName: "short" }));
console.log(Temporal.Now.plainTimeISO("UTC") instanceof Temporal.PlainTime);

attempt("hour 25", () => new Temporal.PlainTime(25));
attempt("Infinity", () => new Temporal.PlainTime(Infinity));
attempt("call", () => Temporal.PlainTime(1));
attempt("reject", () => Temporal.PlainTime.from({ hour: 25 }, { overflow: "reject" }));
attempt("no fields", () => Temporal.PlainTime.from({}));
attempt("date only", () => Temporal.PlainTime.from("2020-01-01"));
attempt("bad string", () => Temporal.PlainTime.from("x"));
attempt("utc", () => Temporal.PlainTime.from("12:00Z"));
attempt("ambiguous", () => Temporal.PlainTime.from("1200"));
attempt("number", () => Temporal.PlainTime.from(5));
attempt("bad overflow", () => Temporal.PlainTime.from({ hour: 1 }, { overflow: "bad" }));
attempt("day unit", () => time.until(early, { largestUnit: "day" }));
attempt("bad increment", () => time.until(early, { smallestUnit: "hour", roundingIncrement: 5 }));
attempt("too large increment", () => time.until(early, { smallestUnit: "hour", roundingIncrement: 24 }));
attempt("larger smallest", () => time.until(early, { largestUnit: "second", smallestUnit: "hour" }));
attempt("round nothing", () => time.round());
attempt("round empty", () => time.round({}));
attempt("round day", () => time.round("day"));
attempt("round number", () => time.round(5));
attempt("round increment", () => time.round({ smallestUnit: "minute", roundingIncrement: 7 }));
attempt("with empty", () => time.with({}));
attempt("with time", () => time.with(early));
attempt("with calendar", () => time.with({ calendar: "iso8601", hour: 1 }));
attempt("with reject", () => time.with({ hour: 30 }, { overflow: "reject" }));
attempt("hour string", () => time.toString({ smallestUnit: "hour" }));
attempt("locale year", () => time.toLocaleString("en-US", { year: "numeric" }));
attempt("locale dateStyle", () => time.toLocaleString("en-US", { dateStyle: "short" }));
attempt("valueOf", () => time.valueOf());
attempt("receiver", () => Temporal.PlainTime.prototype.hour);
attempt("now zone", () => Temporal.Now.plainTimeISO("Mars"));
