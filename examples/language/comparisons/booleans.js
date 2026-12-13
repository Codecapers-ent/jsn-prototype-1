// Shows truthy and falsy values and the boolean operators, including short circuits.
const values = [
  ["0", 0],
  ["-0", -0],
  ["1", 1],
  ['""', ""],
  ['"0"', "0"],
  ['" "', " "],
  ["null", null],
  ["undefined", undefined],
  ["NaN", NaN],
  ["[]", []],
  ["{}", {}],
  ["false", false],
  ["true", true],
  ["0n", 0n],
  ["Infinity", Infinity],
]
for (const [label, value] of values) {
  console.log(label, "is", Boolean(value) ? "truthy" : "falsy")
}

console.log(!true, !0, !!"text", !!null)
console.log(true && "second", 0 && "second", "" || "fallback", "first" || "second")
console.log(null && undefined, undefined || null)

const calls = []
function record(label, result) {
  calls.push(label)
  return result
}
record("a", false) && record("b", true)
record("c", true) || record("d", true)
record("e", true) && record("f", false) || record("g", true)
console.log("calls made:", calls.join(" "))

const isAdult = age => age >= 18
const canVote = (age, isCitizen) => isAdult(age) && isCitizen
console.log(canVote(20, true), canVote(16, true), canVote(30, false))
console.log(new Boolean(false) ? "a Boolean object is truthy" : "falsy")
console.log(true + true, true * 10, false - 1)
