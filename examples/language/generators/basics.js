// Writes generator functions and steps through them with next, for-of and spread.
function* threeSteps() {
  console.log("  started")
  yield "first"
  console.log("  resumed once")
  yield "second"
  console.log("  resumed twice")
  return "done"
}

const steps = threeSteps()
console.log("created, nothing has run yet")
console.log(steps.next())
console.log(steps.next())
console.log(steps.next())
console.log(steps.next())

console.log("for-of skips the return value:", [...threeSteps()])

function* range(start, end, step = 1) {
  for (let value = start; value < end; value += step) {
    yield value
  }
}
console.log([...range(0, 10, 3)], Array.from(range(5, 8)))

function* withInput() {
  const name = yield "what is your name?"
  const age = yield `hello ${name}, how old are you?`
  return `${name} is ${age}`
}
const conversation = withInput()
console.log(conversation.next("ignored").value)
console.log(conversation.next("Sol").value)
console.log(conversation.next(33).value)

const generatorObject = {
  *items() {
    yield* ["method", "generator"]
  },
}
console.log([...generatorObject.items()].join(" "))

class Tree {
  constructor(value, children = []) {
    this.value = value
    this.children = children
  }
  *[Symbol.iterator]() {
    yield this.value
    for (const child of this.children) {
      yield* child
    }
  }
}
const tree = new Tree(1, [new Tree(2, [new Tree(3)]), new Tree(4)])
console.log("tree in depth-first order:", [...tree].join(" "))

const generator = range(0, 1)
console.log(generator[Symbol.iterator]() === generator, Object.prototype.toString.call(generator))
