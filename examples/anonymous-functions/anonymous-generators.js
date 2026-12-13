//
// Uses anonymous generator functions: generator expressions stored in variables and passed as
// arguments, a generator expression as the Symbol.iterator of an object, generators returned from
// arrows, and an immediately invoked generator expression.
//

const evens = function* (limit) {
  for (let value = 0; value <= limit; value += 2) {
    yield value
  }
}
console.log("generator expression:", [...evens(8)].join(" "), "name:", evens.name)

//
// Collects at most count values from the iterator the factory makes.
//
function takeFrom(factory, count) {
  const values = []
  for (const value of factory()) {
    if (values.length === count) {
      break
    }
    values.push(value)
  }
  return values
}
console.log("passed as an argument:", takeFrom(function* () {
  let [previous, current] = [0, 1]
  while (true) {
    yield previous;
    [previous, current] = [current, previous + current]
  }
}, 10).join(" "))

const range = {
  from: 3,
  to: 6,
  [Symbol.iterator]: function* () {
    for (let value = this.from; value <= this.to; value += 1) {
      yield value
    }
  },
}
console.log("as Symbol.iterator:", [...range].join(" "), "name:", range[Symbol.iterator].name)

const repeat = (value, times) => (function* () {
  for (let count = 0; count < times; count += 1) {
    yield value
  }
})()
console.log("returned from an arrow:", [...repeat("ab", 3)].join(""))

const letters = (function* () {
  yield* "xyz"
  return "done"
})()
console.log("called at once:", letters.next().value, letters.next().value, letters.next().value)
console.log("the return value:", JSON.stringify(letters.next()))

const mapIterator = (fn) => function* (source) {
  for (const value of source) {
    yield fn(value)
  }
}
const doubled = mapIterator((value) => value * 2)
console.log("a generator made by an arrow:", [...doubled([1, 2, 3])].join(" "))

const talk = function* () {
  const name = yield "what is your name?"
  const colour = yield `hello ${name}, what is your favourite colour?`
  return `${name} likes ${colour}`
}()
console.log(talk.next().value)
console.log(talk.next("Ada").value)
console.log(talk.next("green").value)
