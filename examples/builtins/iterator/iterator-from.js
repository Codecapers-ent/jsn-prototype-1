//
// Iterator.from wraps any iterator or iterable in an object that has the helpers, and a class can
// extend Iterator to get them too.
//

const plain = {
  current: 0,
  next() {
    this.current++
    return this.current <= 3
      ? { value: this.current, done: false }
      : { value: undefined, done: true }
  },
}
const wrapped = Iterator.from(plain)
console.log(
  wrapped instanceof Iterator,
  wrapped
    .map((value) => value * 100)
    .toArray()
    .join(","),
)

const fromIterable = Iterator.from(new Set([1, 2]))
console.log(fromIterable.toArray().join(","))

const arrayIterator = [1, 2].values()
console.log(Iterator.from(arrayIterator) === arrayIterator)

class Countdown extends Iterator {
  constructor(start) {
    super()
    this.remaining = start
  }
  next() {
    return this.remaining > 0
      ? { value: this.remaining--, done: false }
      : { value: undefined, done: true }
  }
}
console.log(
  new Countdown(5)
    .filter((value) => value % 2 === 1)
    .toArray()
    .join(","),
)
console.log([...new Countdown(3)].join(","), Object.prototype.toString.call(new Countdown(1)))
console.log(Iterator.prototype[Symbol.toStringTag], typeof Iterator.from("text").next)
try {
  new Iterator()
} catch (error) {
  console.log("new Iterator(): " + error.constructor.name)
}
