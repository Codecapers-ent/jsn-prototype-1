//
// Intl.Collator with English rules: letters sort by base letter, then accents, then case; the
// sensitivity, numeric, caseFirst and ignorePunctuation options change which differences count;
// and String.prototype.localeCompare uses the same comparison.
//

const words = ["résumé", "Resume", "resume", "rèsume", "apple", "Apple", "Zebra", "zebra", "éclair", "eclair"]
const collator = new Intl.Collator("en")
console.log(words.slice().sort(collator.compare).join(" "))
console.log(collator.compare === collator.compare, collator.compare.name === "", collator.compare.length)

const files = ["file10.txt", "file2.txt", "File1.txt", "file1.txt", "file02.txt"]
console.log(files.slice().sort(new Intl.Collator("en", { numeric: true }).compare).join(" "))
console.log(files.slice().sort(new Intl.Collator("en-u-kn").compare).join(" "))

for (const sensitivity of ["base", "accent", "case", "variant"]) {
  const compare = new Intl.Collator("en", { sensitivity }).compare
  console.log(sensitivity, compare("a", "A"), compare("a", "á"), compare("a", "b"))
}

console.log(["b", "B", "a", "A"].sort(new Intl.Collator("en", { caseFirst: "upper" }).compare).join(" "))
console.log(new Intl.Collator("en", { ignorePunctuation: true }).compare("co-op", "coop"))
console.log(new Intl.Collator("en").compare("co-op", "coop"))

console.log(new Intl.Collator("en-US", { usage: "search", sensitivity: "base" }).resolvedOptions())
console.log(new Intl.Collator("en-GB-u-kn-kf-upper").resolvedOptions())
console.log(Intl.Collator.supportedLocalesOf(["en-GB", "en-u-kn-true"]))

console.log("a".localeCompare("B"), "B".localeCompare("a"), "a".localeCompare("A", "en", { sensitivity: "base" }))
console.log(["ä", "z", "a", "æ", "ae"].sort((left, right) => left.localeCompare(right)).join(" "))

try {
  new Intl.Collator("en", { sensitivity: "loud" })
} catch (error) {
  console.log(error.name, error.message)
}
try {
  Intl.Collator.prototype.resolvedOptions.call({})
} catch (error) {
  console.log(error.name, error.message)
}
console.log(Object.prototype.toString.call(collator), collator)
