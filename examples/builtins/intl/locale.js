//
// Intl.Locale: tags parsed and canonicalized, options that change a tag, the getters, likely
// subtags added and removed, what each locale's data says about calendars, hour cycles, numbering
// systems, time zones, text direction and the week, and the errors for bad tags and options.
//

const tags = ["en-US", "EN-latn-gb", "de-DE-1996", "zh-TW", "sh", "iw-IL", "ar-EG", "fa", "ja-JP-u-ca-japanese-hc-h23", "und"]
for (const tag of tags) {
  const locale = new Intl.Locale(tag)
  console.log(String(locale), "|", String(locale.maximize()), "|", String(locale.minimize()))
  console.log("  ", locale.language, locale.script, locale.region, locale.baseName, locale.calendar, locale.hourCycle)
  console.log("  ", locale.getCalendars(), locale.getHourCycles(), locale.getNumberingSystems(), locale.getCollations())
  console.log("  ", locale.getTextInfo(), locale.getWeekInfo(), (locale.getTimeZones() ?? []).slice(0, 3))
}

const options = { language: "fr", region: "CA", calendar: "gregory", hourCycle: "h11", numeric: true, caseFirst: "upper", firstDayOfWeek: 1 }
const changed = new Intl.Locale("en-US-u-nu-latn", options)
console.log(String(changed), changed.numeric, changed.caseFirst, changed.firstDayOfWeek, changed.numberingSystem)
console.log(new Intl.Locale(changed).toString(), Intl.getCanonicalLocales(changed))
console.log(new Intl.Locale("en-u-ca").calendar, new Intl.Locale("en-u-ca").getCalendars())
console.log(changed, Object.prototype.toString.call(changed), Intl.Locale.length)

for (const [tag, settings] of [[undefined], [""], ["en-"], ["en", { region: "A" }], ["en", { hourCycle: "h1" }], ["en", { calendar: "x" }]]) {
  try {
    new Intl.Locale(tag, settings)
  } catch (error) {
    console.log(error.name, error.message)
  }
}
try {
  Intl.Locale("en")
} catch (error) {
  console.log(error.name, error.message)
}
try {
  Intl.Locale.prototype.maximize.call({})
} catch (error) {
  console.log(error.name, error.message)
}
