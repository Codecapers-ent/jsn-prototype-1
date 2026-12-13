// Writes iterables with their own next methods and uses them with for-of, spread and destructuring.
class Countdown {
  constructor(start) {
    this.start = start
  }
  [Symbol.iterator]() {
    let current = this.start
    return {
      next() {
        if (current < 0) {
          return { value: undefined, done: true }
        }
        return { value: current--, done: false }
      },
    }
  }
}
for (const value of new Countdown(3)) {
  console.log("countdown", value)
}
console.log([...new Countdown(5)].join(" "))
const [first, second] = new Countdown(9)
console.log(first, second)

const fibonacci = {
  [Symbol.iterator]() {
    let previous = 0
    let current = 1
    return {
      next() {
        const value = previous
        ;[previous, current] = [current, previous + current]
        return { value, done: false }
      },
      [Symbol.iterator]() {
        return this
      },
    }
  },
}
const firstTen = []
for (const value of fibonacci) {
  if (firstTen.length === 10) {
    break
  }
  firstTen.push(value)
}
console.log(firstTen.join(","))

const iterator = [10, 20, 30][Symbol.iterator]()
console.log(iterator.next(), iterator.next(), iterator.next(), iterator.next())

const manual = "ok"[Symbol.iterator]()
let step = manual.next()
while (!step.done) {
  console.log("manual step", step.value)
  step = manual.next()
}
console.log(Array.from(new Countdown(2), value => value * 100))
