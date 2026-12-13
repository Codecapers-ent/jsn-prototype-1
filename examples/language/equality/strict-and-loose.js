// Compares values with == and === side by side to show where coercion changes the answer.
const pairs = [
  [1, "1"],
  [0, ""],
  [0, "0"],
  ["", "0"],
  [null, undefined],
  [null, 0],
  [undefined, 0],
  [false, "0"],
  [false, ""],
  [true, 1],
  [true, "1"],
  [true, "true"],
  [NaN, NaN],
  [[], ""],
  [[1], 1],
  [[1, 2], "1,2"],
  ["abc", new String("abc")],
  [-0, 0],
]
function show(value) {
  if (typeof value === "string") {
    return JSON.stringify(value)
  }
  if (Array.isArray(value)) {
    return `[${value}]`
  }
  if (typeof value === "object" && value !== null) {
    return "String object"
  }
  return Object.is(value, -0) ? "-0" : String(value)
}

for (const [left, right] of pairs) {
  console.log(`${show(left)} == ${show(right)}: ${left == right}, ===: ${left === right}`)
}

const first = { id: 1 }
const second = { id: 1 }
const alias = first
console.log("different objects:", first == second, first === second)
console.log("same object:", first === alias)
console.log("not equal operators:", 1 != "1", 1 !== "1", null != undefined, null !== undefined)
