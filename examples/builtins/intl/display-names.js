//
// Intl.DisplayNames: the English names of languages (with and without dialect names), regions,
// scripts, currencies, calendars and date fields in each style, the code itself or undefined for
// a code with no name, resolvedOptions and the errors for bad calls.
//

const show = (run) => {
  try {
    return JSON.stringify(run())
  } catch (error) {
    return `${error.name}: ${error.message}`
  }
}

const codes = {
  language: ["en", "en-US", "en-GB", "zh-Hant-TW", "zh-Hans", "sr-ME", "nl-BE", "es-419", "de-DE-1901", "en-US-posix", "en-u-va-posix", "sl-rozaj-biske", "iw", "sh", "und-US", "xx-Latn", "en-CC", "az", "hy-arevela", "en-u-ca-buddhist", "i-klingon"],
  region: ["US", "GB", "HK", "001", "419", "ZZ", "XK", "BU", "us", "AA", "USA"],
  script: ["Latn", "Hans", "Cans", "Zzzz", "latn", "Qaaa", "Lat"],
  currency: ["USD", "eur", "CNH", "XAU", "ABC", "abc", "US"],
  calendar: ["gregory", "islamic-civil", "ethioaa", "iso8601", "islamicc", "foo", "gregorian"],
  dateTimeField: ["era", "year", "quarter", "month", "weekOfYear", "weekday", "day", "dayPeriod", "hour", "minute", "second", "timeZoneName", "Era"],
}
for (const [type, list] of Object.entries(codes)) {
  for (const style of ["long", "short", "narrow"]) {
    for (const fallback of ["code", "none"]) {
      const names = new Intl.DisplayNames("en", { type, style, fallback })
      console.log(type, style, fallback, list.map((code) => show(() => names.of(code))).join(" | "))
    }
  }
}
const standard = new Intl.DisplayNames("en-US", { type: "language", languageDisplay: "standard" })
console.log(["en-US", "zh-Hans", "ar-001", "fa-AF"].map((code) => standard.of(code)).join(" | "))
console.log(standard.resolvedOptions(), new Intl.DisplayNames("en", { type: "region" }).resolvedOptions())
console.log(Intl.DisplayNames.supportedLocalesOf(["en-GB", "en"]), Object.prototype.toString.call(standard))
console.log(Intl.DisplayNames.length, Intl.DisplayNames.prototype.of.length, Object.getOwnPropertyNames(Intl.DisplayNames.prototype))

const read = []
new Intl.DisplayNames("en", new Proxy({ type: "region" }, { get: (target, key) => (read.push(String(key)), target[key]) }))
console.log(read.join(", "))

for (const attempt of [
  () => Intl.DisplayNames("en", { type: "region" }),
  () => new Intl.DisplayNames("en"),
  () => new Intl.DisplayNames("en", {}),
  () => new Intl.DisplayNames("en", null),
  () => new Intl.DisplayNames("en", { type: "planet" }),
  () => new Intl.DisplayNames("en", { type: "region", style: "tiny" }),
  () => standard.of(),
  () => standard.of(Symbol()),
  () => Intl.DisplayNames.prototype.of.call({}, "en"),
]) {
  console.log(show(attempt))
}
