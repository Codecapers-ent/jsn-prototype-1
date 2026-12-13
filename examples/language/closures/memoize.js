// Caches results in a closure so a slow recursive function runs once per input.
function memoize(compute) {
  const cache = new Map()
  let misses = 0
  const remembered = argument => {
    if (!cache.has(argument)) {
      misses++
      cache.set(argument, compute(argument))
    }
    return cache.get(argument)
  }
  remembered.misses = () => misses
  return remembered
}

const fibonacci = memoize(position => (position < 2 ? position : fibonacci(position - 1) + fibonacci(position - 2)))
console.log(fibonacci(50))
console.log(fibonacci(90))
console.log("computed", fibonacci.misses(), "values")

function makeAdder(amount) {
  return value => value + amount
}
const addFive = makeAdder(5)
const addTen = makeAdder(10)
console.log(addFive(1), addTen(1), makeAdder(-3)(3))

function compose(...functions) {
  return value => functions.reduceRight((result, apply) => apply(result), value)
}
const double = value => value * 2
console.log(compose(addFive, double)(10), compose(double, addFive)(10))

function curry(compute) {
  return function collect(...gathered) {
    if (gathered.length >= compute.length) {
      return compute(...gathered)
    }
    return (...more) => collect(...gathered, ...more)
  }
}
const volume = curry((width, height, depth) => width * height * depth)
console.log(volume(2)(3)(4), volume(2, 3)(4), volume(2)(3, 4))
