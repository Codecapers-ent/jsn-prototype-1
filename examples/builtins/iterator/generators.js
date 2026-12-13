//
// Generators implement the iterator protocol: next passes a value in, return and throw finish the
// generator early and run its finally blocks, and yield* delegates to another iterable.
//

function* conversation() {
  const name = yield "What is your name?"
  const color = yield `Hello ${name}, favourite colour?`
  return `${name} likes ${color}`
}
const talk = conversation()
console.log(JSON.stringify(talk.next("ignored")))
console.log(JSON.stringify(talk.next("Ada")))
console.log(JSON.stringify(talk.next("green")))
console.log(JSON.stringify(talk.next()))

function* withCleanup() {
  try {
    yield 1
    yield 2
  } finally {
    console.log("cleanup runs")
  }
}
const early = withCleanup()
early.next()
console.log(JSON.stringify(early.return("stopped")))
console.log(JSON.stringify(early.next()))

const thrown = withCleanup()
thrown.next()
try {
  thrown.throw(new Error("thrown into generator"))
} catch (error) {
  console.log(error.message)
}

function* recovering() {
  while (true) {
    try {
      yield "waiting"
    } catch (error) {
      console.log("caught inside: " + error)
    }
  }
}
const recover = recovering()
recover.next()
console.log(JSON.stringify(recover.throw("problem")))

function* inner() {
  yield "a"
  yield "b"
  return "inner result"
}
function* outer() {
  const result = yield* inner()
  yield result
  yield* [1, 2]
  yield* "xy"
}
console.log([...outer()].join(","))

for (const value of withCleanup()) {
  console.log("loop got " + value)
  break
}

const [first, second] = withCleanup()
console.log(first, second)

const generator = conversation()
console.log(generator[Symbol.iterator]() === generator, Object.prototype.toString.call(generator))
console.log(typeof generator.next, Object.getPrototypeOf(conversation).constructor.name)
try {
  const running = (function* () {
    running.next()
    yield 1
  })()
  running.next()
} catch (error) {
  console.log("generator already running: " + error.constructor.name)
}
