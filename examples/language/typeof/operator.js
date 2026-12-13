// Prints typeof for every kind of value, including undeclared names and functions.
class Animal {}
function regular() {}
const arrow = () => {}
function* generator() {}
async function asynchronous() {}
const results = [
  ["undefined", undefined],
  ["null", null],
  ["true", true],
  ["42", 42],
  ["NaN", NaN],
  ["string", "text"],
  ["bigint", 10n],
  ["symbol", Symbol("tag")],
  ["object", { key: 1 }],
  ["array", [1, 2]],
  ["function", regular],
  ["arrow", arrow],
  ["class", Animal],
  ["generator", generator],
  ["async", asynchronous],
  ["boxed number", new Number(3)],
  ["Math", Math],
  ["regular expression", /x/],
]
for (const [label, value] of results) {
  console.log(label.padEnd(20), typeof value)
}
console.log("undeclared name:", typeof notDeclaredAnywhere)
console.log("typeof typeof:", typeof typeof 1)
console.log("precedence:", typeof 1 + 2, typeof (1 + 2))
