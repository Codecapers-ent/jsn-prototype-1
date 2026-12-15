//
// Intl.ListFormat in English: lists joined with "and", "or" or as units, in the long, short and
// narrow styles, as one string or as parts, and the errors for items that are not strings.
//

const items = ["bread", "milk", "eggs"]
for (const type of ["conjunction", "disjunction", "unit"]) {
  for (const style of ["long", "short", "narrow"]) {
    const format = new Intl.ListFormat("en", { type, style })
    console.log(type, style, "|", format.format(items), "|", format.format(items.slice(0, 2)))
  }
}

const list = new Intl.ListFormat("en-US")
console.log(list.format([]), list.format(["one"]), list.format(new Set(["tea", "coffee"])))
console.log(list.formatToParts(["x", "y", "z"]))
console.log(list.resolvedOptions())
console.log(Intl.ListFormat.supportedLocalesOf("en-AU"))

for (const value of [[1, 2], 5, null]) {
  try {
    list.format(value)
  } catch (error) {
    console.log(error.name, error.message)
  }
}
try {
  Intl.ListFormat()
} catch (error) {
  console.log(error.name, error.message)
}
try {
  new Intl.ListFormat("en", { type: "both" })
} catch (error) {
  console.log(error.name, error.message)
}
console.log(list)
