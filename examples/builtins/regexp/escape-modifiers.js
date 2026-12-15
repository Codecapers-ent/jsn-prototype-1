//
// ES2025 additions to regular expressions: RegExp.escape makes a string safe to embed in a
// pattern, modifiers turn flags on or off inside a group, and duplicate named groups may appear in
// different alternatives. Node v26 lacks all three, so node v26 printed the .out file.
//

console.log(RegExp.escape("a.b*c"))
console.log(RegExp.escape("(1+2)=3?"))
console.log(RegExp.escape("first"), RegExp.escape(" space,comma"))
const userText = "price: $5.00"
console.log(new RegExp(RegExp.escape(userText)).test("the price: $5.00 today"))

console.log(
  /a(?i:b)c/.test("aBc"),
  /a(?i:b)c/.test("aBC"),
  /(?-i:a)b/i.test("aB"),
  /(?-i:a)b/i.test("AB"),
)
console.log(/^(?m:x$)/.test("x\ny"), /(?s:.)/.test("\n"))

const dated = /(?<year>\d{4})-(?<month>\d\d)|(?<month>\d\d)\/(?<year>\d{4})/
console.log(dated.exec("2026-12").groups.year, dated.exec("12/2026").groups.month)
console.log("12/2026".replace(dated, "$<year>.$<month>"))
