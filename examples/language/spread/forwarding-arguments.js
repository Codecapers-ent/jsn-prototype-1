// Forwards arguments with rest and spread through wrappers that log, time and retry calls.
function withLogging(name, action) {
  return (...args) => {
    console.log(`calling ${name}(${args.join(", ")})`)
    const result = action(...args)
    console.log(`${name} returned ${result}`)
    return result
  }
}
const add = withLogging("add", (...numbers) => numbers.reduce((sum, number) => sum + number, 0))
add(1, 2, 3)
add(...[10, 20], 30, ...[])

function partial(action, ...fixed) {
  return (...rest) => action(...fixed, ...rest)
}
const greet = (greeting, name, punctuation) => `${greeting}, ${name}${punctuation}`
const hello = partial(greet, "Hello")
console.log(hello("Ray", "!"), partial(greet, "Hi", "Jo")("?"))

function retry(action, attempts) {
  return (...args) => {
    for (let attempt = 1; attempt <= attempts; attempt++) {
      try {
        return action(attempt, ...args)
      } catch (error) {
        console.log(`attempt ${attempt} failed: ${error.message}`)
      }
    }
    return "gave up"
  }
}
const flaky = retry((attempt, value) => {
  if (attempt < 3) {
    throw new Error(`not yet (${value})`)
  }
  return `succeeded with ${value}`
}, 4)
console.log(flaky("payload"))

const matrix = [[1, 2], [3, 4], [5, 6]]
const transposed = matrix[0].map((unused, column) => matrix.map(row => row[column]))
console.log(transposed, [].concat(...matrix))
const longest = Math.max(...["a", "abc", "ab"].map(word => word.length))
console.log("longest word length:", longest)
