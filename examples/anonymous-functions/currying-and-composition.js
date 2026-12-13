//
// Builds functions out of other functions: a curry that takes the arguments in any grouping,
// compose and pipe, partial application, and small functions combined into a word counter.
//

//
// Returns a curried form of the function, which waits until it has as many arguments as the
// function declares and then calls it.
//
const curry = (fn) => {
  const curried = (...collected) =>
    collected.length >= fn.length ? fn(...collected) : (...more) => curried(...collected, ...more)
  return curried
}

const volume = curry((length, width, height) => length * width * height)
console.log("curried, one at a time:", volume(2)(3)(4))
console.log("curried, two then one:", volume(2, 3)(4))
console.log("curried, all at once:", volume(2, 3, 4))
const baseTwoByThree = volume(2)(3)
console.log("one curried function reused:", baseTwoByThree(1), baseTwoByThree(10))

const compose = (...fns) => (value) => fns.reduceRight((result, fn) => fn(result), value)
const pipe = (...fns) => (value) => fns.reduce((result, fn) => fn(result), value)

const addOne = (value) => value + 1
const double = (value) => value * 2
const square = (value) => value * value

console.log("compose runs right to left:", compose(addOne, double, square)(3))
console.log("pipe runs left to right:", pipe(addOne, double, square)(3))
console.log("compose of nothing returns the value:", compose()(7))

const partial = (fn, ...fixed) => (...rest) => fn(...fixed, ...rest)
const greet = (greeting, punctuation, name) => `${greeting}, ${name}${punctuation}`
const hello = partial(greet, "Hello", "!")
console.log("partial application:", hello("Ada"), hello("Bo"))

const map = curry((fn, list) => list.map(fn))
const filter = curry((test, list) => list.filter(test))
const sortBy = curry((key, list) => list.slice().sort((left, right) => key(right) - key(left)))
const take = curry((count, list) => list.slice(0, count))

const words = (text) => text.toLowerCase().match(/[a-z]+/g)
const countEach = (list) => Object.entries(
  list.reduce((counts, word) => ({ ...counts, [word]: (counts[word] ?? 0) + 1 }), {}),
)
const topWords = pipe(
  words,
  filter((word) => word.length > 2),
  countEach,
  sortBy(([, count]) => count),
  take(3),
  map(([word, count]) => `${word}=${count}`),
)
const text = "The cat and the hat. The cat sat. A hat, a cat, and the mat."
console.log("top words:", topWords(text).join(" "))

const flip = (fn) => (first, second, ...rest) => fn(second, first, ...rest)
const divide = (left, right) => left / right
console.log("flip:", divide(10, 2), flip(divide)(10, 2))

const not = (test) => (...args) => !test(...args)
const isEven = (value) => value % 2 === 0
console.log("not:", [1, 2, 3, 4].filter(not(isEven)).join(" "))
