//
// Calls function expressions and arrow functions the moment they are defined, in each form the
// language allows, to make private state, to compute a value once and to run async code.
//

const fromParentheses = (function () {
  return "parentheses around the function"
})()
console.log(fromParentheses)

const fromOuterParentheses = (function () {
  return "parentheses around the whole call"
}())
console.log(fromOuterParentheses)

const fromArrow = (() => "an arrow function")()
console.log(fromArrow)

const withArguments = (function (left, right) {
  return left * right
})(6, 7)
console.log("with arguments:", withArguments)

const negated = !function () {
  return false
}()
console.log("after the not operator:", negated)

const voided = void function () {
  console.log("run under void")
}()
console.log("void gives", voided)

const counter = (function () {
  let count = 0
  return {
    increment() {
      count += 1
      return count
    },
    reset() {
      count = 0
    },
  }
})()
counter.increment()
counter.increment()
console.log("module pattern:", counter.increment(), "count is hidden:", counter.count)
counter.reset()
console.log("after reset:", counter.increment())

const table = (() => {
  const squares = []
  for (let value = 0; value < 5; value += 1) {
    squares.push(value * value)
  }
  return squares
})()
console.log("computed once:", table.join(" "))

const factorial = (function fact(value) {
  return value <= 1 ? 1 : value * fact(value - 1)
})(6)
console.log("a named expression called at once:", factorial)

const message = ((greeting) => (name) => `${greeting}, ${name}`)("Hello")("world")
console.log("an arrow returning an arrow:", message)

;(async () => {
  const value = await Promise.resolve("async arrow")
  console.log("an async arrow called at once:", value)
})()

;(async function () {
  await null
  console.log("an async function expression called at once")
})()

const thisInside = (function () {
  return this
})()
console.log("this inside, in a module:", thisInside)

const thisFromCall = function () {
  return this.label
}.call({ label: "called with call" })
console.log(thisFromCall)
