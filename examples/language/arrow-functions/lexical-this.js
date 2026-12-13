// Shows arrow functions taking this and arguments from the function around them.
class Timer {
  constructor(label) {
    this.label = label
    this.ticks = 0
  }
  runWithArrow(times) {
    const steps = Array.from({ length: times }, (unused, index) => index)
    steps.forEach(() => {
      this.ticks++
    })
    return `${this.label}: ${this.ticks}`
  }
  runWithFunction() {
    const results = []
    ;[1].forEach(function () {
      results.push(this === undefined ? "this is undefined" : "this is set")
    })
    return results[0]
  }
}
const timer = new Timer("arrow timer")
console.log(timer.runWithArrow(3))
console.log(timer.runWithFunction())

const counter = {
  count: 0,
  start() {
    const tick = () => ++this.count
    tick()
    tick()
    return this.count
  },
  arrowMethod: () => typeof this,
}
console.log(counter.start())
console.log("an arrow at the top of a module sees this as", counter.arrowMethod())

function outerArguments() {
  const inner = () => arguments.length
  return inner(1, 2, 3, 4)
}
console.log("arrow reads outer arguments:", outerArguments("a", "b"))

const bound = {
  name: "bound object",
  getName() {
    return (() => this.name).call({ name: "ignored" })
  },
}
console.log("call cannot change an arrow's this:", bound.getName())

function Person(name) {
  this.name = name
  this.introduce = () => `I am ${this.name}`
}
const person = new Person("Ravi")
const introduce = person.introduce
console.log(introduce())
