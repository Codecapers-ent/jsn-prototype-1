//
// Intl.PluralRules: English, German and Indonesian categories, how the digit options change the
// category, notations, selectRange, resolvedOptions and the errors for bad calls.
//

const cardinal = new Intl.PluralRules("en-US")
const ordinal = new Intl.PluralRules("en", { type: "ordinal" })
const numbers = [0, 1, 2, 3, 4, 11, 12, 13, 21, 22, 23, 101, 111, 1.5, -1, "1", 1e21]
console.log(numbers.map((number) => `${number}:${cardinal.select(number)}`).join(" "))
console.log(numbers.map((number) => `${number}:${ordinal.select(number)}`).join(" "))

const suffixes = { one: "st", two: "nd", few: "rd", other: "th" }
console.log([1, 2, 3, 4, 11, 21, 102, 113].map((place) => `${place}${suffixes[ordinal.select(place)]}`).join(", "))

for (const options of [{ minimumFractionDigits: 1 }, { maximumFractionDigits: 0 }, { maximumSignificantDigits: 1 }, { notation: "compact" }, { roundingIncrement: 5, maximumFractionDigits: 1, minimumFractionDigits: 1 }]) {
  const rules = new Intl.PluralRules("en", options)
  console.log(JSON.stringify(options), [1, 1.04, 0.96, 1000, 1500].map((number) => rules.select(number)).join(" "))
}

console.log(cardinal.selectRange(1, 2), cardinal.selectRange(1, 1), ordinal.selectRange(1, 3))
console.log(cardinal.resolvedOptions())
console.log(ordinal.resolvedOptions().pluralCategories, Intl.PluralRules.supportedLocalesOf("en-AU"))
console.log(Object.prototype.toString.call(cardinal), Intl.PluralRules.length, Intl.PluralRules.prototype.select.length)

for (const attempt of [
  () => Intl.PluralRules(),
  () => new Intl.PluralRules("en", { type: "plural" }),
  () => cardinal.select(1n),
  () => cardinal.selectRange(undefined, 1),
  () => cardinal.selectRange(1, NaN),
  () => Intl.PluralRules.prototype.select.call({}, 1),
]) {
  try {
    attempt()
  } catch (error) {
    console.log(error.name, error.message)
  }
}

// German and Indonesian plural rules, and the locales PluralRules supports beyond English.
console.log(Intl.PluralRules.supportedLocalesOf(["ban", "id-u-co-pinyin", "de-ID"], { localeMatcher: "lookup" }).join(", "))
for (const locale of ["de-ID", "id"]) {
  for (const type of ["cardinal", "ordinal"]) {
    const rules = new Intl.PluralRules(locale, { type })
    const options = rules.resolvedOptions()
    console.log(locale, type, options.locale, options.pluralCategories.join(","), [0, 1, 2, 1.5, 21].map((number) => rules.select(number)).join(","))
  }
}
