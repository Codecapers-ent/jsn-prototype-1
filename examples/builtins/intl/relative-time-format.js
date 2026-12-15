//
// Intl.RelativeTimeFormat: the past and the future in each style, numeric "auto" and its words,
// formatToParts with the unit on each number's parts, resolvedOptions and the errors for bad
// calls.
//

const units = ["second", "minute", "hour", "day", "week", "month", "quarter", "year"]
for (const style of ["long", "short", "narrow"]) {
  const always = new Intl.RelativeTimeFormat("en", { style })
  const auto = new Intl.RelativeTimeFormat("en-US", { style, numeric: "auto" })
  for (const unit of units) {
    console.log(style, unit, [-2, -1, -0, 0, 1, 2.5, 1234567].map((value) => always.format(value, unit)).join(" | "))
    console.log(style, unit, "auto", [-1, 0, 1, 0.0004, -1.0004, 3].map((value) => auto.format(value, unit)).join(" | "))
  }
}

const format = new Intl.RelativeTimeFormat("en", { numeric: "auto" })
console.log(JSON.stringify(format.formatToParts(-1234.5, "days")))
console.log(JSON.stringify(format.formatToParts(1, "day")))
console.log(JSON.stringify(format.formatToParts("3", "months")))
console.log(format.resolvedOptions(), Intl.RelativeTimeFormat.supportedLocalesOf(["en-GB", "en"]))
console.log(Object.prototype.toString.call(format), Intl.RelativeTimeFormat.length, Intl.RelativeTimeFormat.prototype.format.length)

for (const attempt of [
  () => Intl.RelativeTimeFormat(),
  () => new Intl.RelativeTimeFormat("en", { style: "tiny" }),
  () => new Intl.RelativeTimeFormat("en", null),
  () => format.format(1, "fortnight"),
  () => format.format(Infinity, "day"),
  () => format.formatToParts(NaN, "day"),
  () => format.format(1n, "day"),
  () => Intl.RelativeTimeFormat.prototype.format.call({}, 1, "day"),
]) {
  try {
    console.log(attempt())
  } catch (error) {
    console.log(error.name, error.message)
  }
}
