//
// The iteration protocol as the language uses it: for-of, spread, destructuring and Array.from all
// call Symbol.iterator and next, and close the iterator with return when they stop early.
//

function makeIterable(label, values) {
  return {
    [Symbol.iterator]() {
      let index = 0
      console.log(label + ": iterator created")
      return {
        next() {
          console.log(label + ": next")
          return index < values.length
            ? { value: values[index++], done: false }
            : { value: undefined, done: true }
        },
        return() {
          console.log(label + ": return")
          return { done: true }
        },
      }
    },
  }
}

for (const value of makeIterable("loop", [1, 2, 3])) {
  if (value === 2) {
    break
  }
}
const [a] = makeIterable("destructure", ["x", "y"])
console.log(a)
console.log([...makeIterable("spread", [1, 2])].length)
const [p, ...rest] = makeIterable("rest", [1, 2, 3])
console.log(p, rest.join(","))
try {
  for (const value of makeIterable("throwing loop", [1])) {
    throw new Error("loop body threw " + value)
  }
} catch (error) {
  console.log(error.message)
}
console.log(Math.max(...makeIterable("arguments", [4, 9, 2])))
new Map(makeIterable("map", [["k", 1]]))

const string = "a😀"
const iterator = string[Symbol.iterator]()
console.log(JSON.stringify(iterator.next()), iterator.next().value.length, iterator.next().done)
