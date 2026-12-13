// Uses the conditional operator, the comma operator, void and grouping.
function classify(value) {
  return value < 0 ? "negative" : value === 0 ? "zero" : value < 10 ? "small" : "large"
}
console.log([-5, 0, 3, 42].map(classify).join(" "))

const isMember = true
const price = isMember ? 8 : 10
console.log("price:", price)

let counter = 0
const result = (counter++, counter++, counter * 10)
console.log("comma returns the last value:", result, counter)

let left = 0
let right = 10
for (; left < right; left++, right--) {}
console.log("comma in a for loop:", left, right)

console.log("void:", void 0, void "anything", typeof void 0)

const calls = []
const pick = (flag) => flag ? (calls.push("yes"), "yes") : (calls.push("no"), "no")
pick(true)
pick(false)
console.log(calls)

console.log("grouping:", (1 + 2) * 3, 1 + 2 * 3)
const nested = true ? false ? "a" : "b" : "c"
console.log("nested without parentheses:", nested)
