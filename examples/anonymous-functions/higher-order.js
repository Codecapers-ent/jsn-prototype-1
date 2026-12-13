//
// Writes functions that take functions and return new ones: once, memoize, a counter factory,
// an adder factory, limit to a number of calls, a logger that wraps any function, and a
// function that returns several closures over the same state.
//

//
// Returns a function that calls fn the first time only and returns that first result after.
//
const once = (fn) => {
  let called = false
  let result
  return function (...args) {
    if (!called) {
      called = true
      result = fn.apply(this, args)
    }
    return result
  }
}

let setups = 0
const setup = once(() => {
  setups += 1
  return "ready"
})
console.log("once:", setup(), setup(), setup(), "ran", setups, "time")

//
// Returns a function that keeps the result of fn for each argument and calls fn once per argument.
//
const memoize = (fn) => {
  const cache = new Map()
  return (argument) => {
    if (!cache.has(argument)) {
      cache.set(argument, fn(argument))
    }
    return cache.get(argument)
  }
}

let slowCalls = 0
const slowSquare = memoize((value) => {
  slowCalls += 1
  return value * value
})
console.log("memoize:", slowSquare(9), slowSquare(9), slowSquare(3), "calls:", slowCalls)

const makeCounter = (start = 0, step = 1) => {
  let current = start
  return () => {
    current += step
    return current
  }
}
const byOne = makeCounter()
const byTen = makeCounter(100, 10)
byOne()
byTen()
console.log("counters keep their own state:", byOne(), byTen(), byOne())

const adder = (amount) => (value) => value + amount
const addFive = adder(5)
const addTen = adder(10)
console.log("adders:", addFive(1), addTen(1), [1, 2, 3].map(adder(100)).join(" "))

//
// Returns a function that calls fn at most count times and returns undefined after that.
//
const limit = (count, fn) => (...args) => {
  if (count <= 0) {
    return undefined
  }
  count -= 1
  return fn(...args)
}
const twice = limit(2, (word) => word.toUpperCase())
console.log("limit:", twice("a"), twice("b"), twice("c"))

//
// Returns a function that prints each call of fn with its arguments and result.
//
const logged = (label, fn) => (...args) => {
  const result = fn(...args)
  console.log(`  ${label}(${args.join(", ")}) = ${result}`)
  return result
}
const loggedMax = logged("max", Math.max)
console.log("logged:")
loggedMax(3, 8, 1)
loggedMax()

//
// Returns deposit, withdraw and balance functions that share one balance.
//
const account = (opening) => {
  let balance = opening
  return {
    deposit: (amount) => {
      balance += amount
      return balance
    },
    withdraw: (amount) => {
      if (amount > balance) {
        return `refused, the balance is ${balance}`
      }
      balance -= amount
      return balance
    },
    balance: () => balance,
  }
}
const savings = account(50)
savings.deposit(25)
console.log("shared state:", savings.withdraw(100), "|", savings.withdraw(30), "|",
  savings.balance())

const applyTimes = (count, fn) => (value) => {
  let result = value
  for (let index = 0; index < count; index += 1) {
    result = fn(result)
  }
  return result
}
console.log("applied ten times:", applyTimes(10, (value) => value * 2)(1))
console.log("a returned function is a new one each call:", adder(1) === adder(1))
