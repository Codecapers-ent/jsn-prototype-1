//
// Functions are values: they close over their variables, return other functions, and call
// themselves by name, including through a named function expression.
//

function makeCounter() {
  let count = 0
  return {
    increment: () => ++count,
    reset() {
      count = 0
    },
  }
}
const counter = makeCounter()
counter.increment()
counter.increment()
console.log(counter.increment())
counter.reset()
console.log(counter.increment())

const factorial = function fact(n) {
  return n <= 1 ? 1 : n * fact(n - 1)
}
console.log(factorial(10))

const compose =
  (...functions) =>
  (value) =>
    functions.reduceRight((result, fn) => fn(result), value)
console.log(
  compose(
    (x) => x + 1,
    (x) => x * 10,
  )(4),
)

const callbacks = []
for (let index = 0; index < 3; index++) {
  callbacks.push(() => index)
}
console.log(callbacks.map((callback) => callback()).join(","))

function memoize(fn) {
  const cache = new Map()
  return (n) => {
    if (!cache.has(n)) {
      cache.set(n, fn(n))
    }
    return cache.get(n)
  }
}
const fibonacci = memoize((n) => (n < 2 ? n : fibonacci(n - 1) + fibonacci(n - 2)))
console.log(fibonacci(90))
