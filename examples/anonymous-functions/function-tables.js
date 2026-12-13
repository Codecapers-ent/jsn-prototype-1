//
// Keeps anonymous functions in arrays, objects and maps, and calls them from there: an operator
// table for a small calculator, a pipeline of steps in an array, a map of handlers keyed by
// command, and a function stored in an array that sees the array as this.
//

const operators = {
  "+": (left, right) => left + right,
  "-": (left, right) => left - right,
  "*": function (left, right) {
    return left * right
  },
  "/": (left, right) => {
    if (right === 0) {
      throw new RangeError("division by zero")
    }
    return left / right
  },
}

//
// Works out a postfix expression, such as "3 4 + 2 *", with the operator table.
//
function evaluate(expression) {
  const stack = []
  for (const token of expression.split(" ")) {
    if (token in operators) {
      const right = stack.pop()
      const left = stack.pop()
      stack.push(operators[token](left, right))
    } else {
      stack.push(Number(token))
    }
  }
  return stack.pop()
}
console.log("3 4 + 2 * =", evaluate("3 4 + 2 *"))
console.log("10 2 8 * + 3 - =", evaluate("10 2 8 * + 3 -"))
try {
  evaluate("1 0 /")
} catch (error) {
  console.log("1 0 / throws", error.message)
}

const steps = [
  (text) => text.trim(),
  (text) => text.toLowerCase(),
  (text) => text.replace(/\s+/g, "-"),
  function (text) {
    return text.replace(/[^a-z0-9-]/g, "")
  },
]
const slug = steps.reduce((text, step) => step(text), "  Hello, Anonymous World!  ")
console.log("pipeline:", slug)

const handlers = new Map([
  ["greet", (name) => `hello ${name}`],
  ["shout", (name) => `${name.toUpperCase()}!`],
  ["count", (name) => `${name.length} letters`],
])
for (const command of ["greet", "shout", "count", "missing"]) {
  const handler = handlers.get(command) ?? (() => `no handler for ${command}`)
  console.log(`${command}:`, handler("ada"))
}

const callbacks = [
  function () {
    return this.length
  },
  () => "arrow",
]
console.log("a function called from an array gets the array as this:", callbacks[0]())

const validators = {
  required: (value) => value !== "" || "is required",
  short: (value) => value.length <= 5 || "is too long",
  lower: (value) => value === value.toLowerCase() || "must be lower case",
}
for (const input of ["ok", "", "TooLong"]) {
  const problems = Object.entries(validators)
    .map(([name, check]) => [name, check(input)])
    .filter(([, result]) => result !== true)
    .map(([, result]) => result)
  console.log(JSON.stringify(input), problems.length === 0 ? "passes" : problems.join(", "))
}

const matrix = [
  [(value) => value + 1, (value) => value * 2],
  [(value) => value - 3, (value) => value ** 2],
]
const cells = matrix.map((row) => row.map((cell) => cell(5)).join(",")).join(" | ")
console.log("functions in nested arrays:", cells)
