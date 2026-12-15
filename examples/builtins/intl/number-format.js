//
// Intl.NumberFormat: decimals, percents, currencies and units in every display; compact,
// scientific and engineering notation; the digit options, rounding modes, increments and
// priorities; signs and accounting; formatToParts, ranges and their parts; resolvedOptions; and
// the errors for bad options and receivers. Number.prototype.toLocaleString and
// BigInt.prototype.toLocaleString go through the same formatter.
//

const values = [0, -0, 1, -1.5, 1234.5678, 0.000123, 987654321.987, 1e21, -Infinity, NaN]
const show = (format, value) => {
  try {
    return format.format(value)
  } catch (error) {
    return `${error.name}: ${error.message}`
  }
}

const settings = [
  {},
  { style: "percent" },
  { style: "currency", currency: "EUR" },
  { style: "currency", currency: "JPY", currencyDisplay: "code" },
  { style: "currency", currency: "USD", currencyDisplay: "name", currencySign: "accounting" },
  { style: "currency", currency: "GBP", currencyDisplay: "narrowSymbol", currencySign: "accounting" },
  { style: "unit", unit: "kilometer-per-hour" },
  { style: "unit", unit: "liter", unitDisplay: "long" },
  { style: "unit", unit: "megabyte", unitDisplay: "narrow" },
  { notation: "compact" },
  { notation: "compact", compactDisplay: "long" },
  { notation: "scientific", maximumFractionDigits: 2 },
  { notation: "engineering", signDisplay: "always" },
  { maximumSignificantDigits: 3, signDisplay: "exceptZero" },
  { minimumIntegerDigits: 4, minimumFractionDigits: 2, useGrouping: false },
  { maximumFractionDigits: 0, roundingMode: "floor" },
  { maximumFractionDigits: 2, minimumFractionDigits: 2, roundingIncrement: 25 },
  { minimumSignificantDigits: 2, maximumFractionDigits: 1, roundingPriority: "morePrecision" },
  { maximumFractionDigits: 2, trailingZeroDisplay: "stripIfInteger", signDisplay: "negative" },
  { useGrouping: "min2" },
]
for (const options of settings) {
  const format = new Intl.NumberFormat("en-US", options)
  console.log(JSON.stringify(options))
  console.log("  ", values.map((value) => show(format, value)).join(" | "))
}

const money = new Intl.NumberFormat("en", { style: "currency", currency: "CHF", signDisplay: "always" })
console.log(money.formatToParts(-1234.5))
console.log(money.formatRange(3, 5), "|", money.formatRange(-2, -1), "|", money.formatRange(2.999, 3.001))
console.log(money.formatRangeToParts(1000, 2500))
const distance = new Intl.NumberFormat("en", { style: "unit", unit: "mile", unitDisplay: "long", notation: "compact" })
console.log(distance.formatRange(1, 1), "|", distance.formatRange(1500, 2500000), "|", distance.formatRange(-0, 0))
console.log(new Intl.NumberFormat("en", { maximumFractionDigits: 0 }).formatRange(0.9, 1.1))

console.log(new Intl.NumberFormat("en").format("1234567890123456789012345.6789"), new Intl.NumberFormat("en").format(12345678901234567890n))
console.log(new Intl.NumberFormat("en", { notation: "compact" }).format("1e-400"), new Intl.NumberFormat("en").format(" 0x1F "))

const bound = new Intl.NumberFormat("en", { style: "percent" }).format
console.log([0.1, 0.256, 1].map(bound))
console.log(new Intl.NumberFormat("en", { style: "currency", currency: "KWD" }).resolvedOptions())
console.log(new Intl.NumberFormat("en", { notation: "compact", roundingPriority: "lessPrecision" }).resolvedOptions())
console.log(Intl.NumberFormat.supportedLocalesOf(["en-GB", "en-u-nu-latn"]), Intl.NumberFormat.length)
console.log(Object.prototype.toString.call(new Intl.NumberFormat()), typeof Intl.NumberFormat.prototype.formatRange)

console.log((1234.5).toLocaleString(), (1234.5).toLocaleString("en", { style: "currency", currency: "USD" }))
console.log((-0.25).toLocaleString(undefined, { style: "percent", signDisplay: "exceptZero" }), (2n ** 70n).toLocaleString("en"))

const legacy = Object.create(Intl.NumberFormat.prototype)
console.log(Intl.NumberFormat.call(legacy) === legacy, Object.getOwnPropertySymbols(legacy).length)

const bad = [
  [{ style: "currency" }],
  [{ style: "currency", currency: "us" }],
  [{ style: "unit", unit: "foot-pound" }],
  [{ maximumFractionDigits: 101 }],
  [{ roundingIncrement: 3 }],
  [{ roundingIncrement: 10, maximumFractionDigits: 2 }],
  [{ notation: "standard", compactDisplay: "x" }],
  [{ numberingSystem: "x" }],
]
for (const [options] of bad) {
  try {
    new Intl.NumberFormat("en", options)
  } catch (error) {
    console.log(error.name, error.message)
  }
}
for (const [start, end] of [[undefined, 1], [1, NaN], ["abc", 1]]) {
  try {
    new Intl.NumberFormat("en").formatRange(start, end)
  } catch (error) {
    console.log(error.name, error.message)
  }
}
try {
  Intl.NumberFormat.prototype.resolvedOptions.call({})
} catch (error) {
  console.log(error.name, error.message)
}
