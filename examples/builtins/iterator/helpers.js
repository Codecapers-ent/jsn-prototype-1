//
// The ES2025 iterator helpers on Iterator.prototype: map, filter, take, drop, flatMap, reduce,
// toArray, forEach, some, every and find. They work lazily, pulling one value at a time.
//

function* naturals() {
  let value = 1
  while (true) {
    yield value++
  }
}

console.log(
  naturals()
    .map((value) => value * value)
    .filter((value) => value % 2 === 1)
    .take(5)
    .toArray()
    .join(","),
)
console.log(naturals().drop(10).take(3).toArray().join(","))
console.log(
  naturals()
    .take(4)
    .flatMap((value) => [value, -value])
    .toArray()
    .join(","),
)
console.log(
  naturals()
    .take(5)
    .reduce((sum, value) => sum + value),
  naturals()
    .take(3)
    .reduce((sum, value) => sum + value, 100),
)
console.log(
  naturals().some((value) => value > 3),
  naturals()
    .take(3)
    .every((value) => value < 5),
  naturals().find((value) => value % 7 === 0),
)
naturals()
  .take(3)
  .forEach((value, index) => console.log("forEach", value, index))
console.log(
  naturals()
    .map((value, index) => `${index}:${value}`)
    .take(3)
    .toArray()
    .join(" "),
)

const pulled = []
const lazy = naturals().map((value) => {
  pulled.push(value)
  return value
})
console.log(pulled.length)
lazy.next()
lazy.next()
console.log(pulled.join(","))

console.log(
  [10, 20, 30]
    .values()
    .map((value) => value / 10)
    .toArray()
    .join(","),
)
console.log(
  new Set(["a", "b"])
    .values()
    .map((letter) => letter.toUpperCase())
    .toArray()
    .join(""),
)
console.log(
  new Map([["k", 1]])
    .entries()
    .map(([key, value]) => key + value)
    .toArray()
    .join(""),
)
console.log("abc"[Symbol.iterator]().drop(1).toArray().join(""))

try {
  naturals().take(-1)
} catch (error) {
  console.log("take(-1): " + error.constructor.name)
}
try {
  naturals()
    .flatMap((value) => value)
    .next()
} catch (error) {
  console.log("flatMap to a number: " + error.constructor.name)
}
try {
  ;[].values().reduce((a, b) => a + b)
} catch (error) {
  console.log("reduce of nothing: " + error.constructor.name)
}
console.log(naturals().take(0).toArray().length, typeof Iterator.prototype.map)

// A helper suspended at a yield is still running while its iterator closes, so a call back
// into it throws; drop never reads the values it skips.
{
  let helper
  const underlying = {
    next: () => ({ value: 1, done: false }),
    return() {
      try {
        helper.next()
      } catch (error) {
        console.log("next while closing: " + error.constructor.name)
      }
      return {}
    },
    __proto__: Iterator.prototype,
  }
  helper = underlying.map((x) => x)
  helper.next()
  helper.return()
  const counted = {
    count: 0,
    next() {
      const self = this
      return {
        done: false,
        get value() {
          self.count += 1
          return 7
        },
      }
    },
    __proto__: Iterator.prototype,
  }
  console.log(counted.drop(3).next().value, "values read:", counted.count)
}
