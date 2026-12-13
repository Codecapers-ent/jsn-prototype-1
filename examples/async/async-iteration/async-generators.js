//
// Drives async generators: next, return and throw each return a promise of an iterator result,
// calls queue up while the generator is busy, an await inside the generator pauses it, and yield*
// hands over to another async generator or to a plain iterable.
//

//
// Waits the delay in milliseconds.
//
function sleep(milliseconds) {
  return new Promise((resolve) => {
    setTimeout(resolve, milliseconds)
  })
}

//
// Yields the numbers from start up to end, waiting before each one, so each next call settles
// only after a timer.
//
async function* countSlowly(start, end) {
  for (let value = start; value <= end; value += 1) {
    await sleep(5)
    yield value
  }
  return "count done"
}

//
// Yields a fixed list, then everything the inner generators yield, then the value yield* returned.
//
async function* combine() {
  yield "own value"
  const innerResult = yield* countSlowly(1, 2)
  yield `inner returned ${innerResult}`
  yield* ["from", "an array"]
}

//
// Receives values through next and prints them, and runs its finally block when return is called.
//
async function* echo() {
  try {
    let received = yield "ready"
    while (true) {
      received = yield `echo ${received}`
    }
  } finally {
    console.log("echo cleans up")
  }
}

//
// Catches an error thrown in through throw() and yields once more before it finishes.
//
async function* recoverable() {
  try {
    yield "first"
  } catch (error) {
    console.log(`the generator caught: ${error.message}`)
    yield "after the catch"
  }
}

//
// Formats an iterator result as one line.
//
function describe(result) {
  return `{ value: ${result.value}, done: ${result.done} }`
}

//
// Runs every case in turn.
//
async function main() {
  const counter = countSlowly(1, 3)
  console.log(`calling the generator returns an ${counter[Symbol.toStringTag]}`)
  const pending = [counter.next(), counter.next(), counter.next(), counter.next(), counter.next()]
  console.log(`queued ${pending.length} next calls before any settled`)
  for (const result of await Promise.all(pending)) {
    console.log(describe(result))
  }

  const values = []
  for await (const value of combine()) {
    values.push(value)
  }
  console.log(`combine yielded: ${values.join(" | ")}`)

  const talker = echo()
  console.log(describe(await talker.next("ignored first value")))
  console.log(describe(await talker.next("hello")))
  console.log(describe(await talker.next("world")))
  console.log(describe(await talker.return("stopped")))
  console.log(describe(await talker.next("after return")))

  const catcher = recoverable()
  console.log(describe(await catcher.next()))
  console.log(describe(await catcher.throw(new Error("thrown in from outside"))))
  console.log(describe(await catcher.next()))

  const unstarted = recoverable()
  try {
    await unstarted.throw(new Error("thrown before the start"))
  } catch (error) {
    console.log(`throw on a generator that never started rejects: ${error.message}`)
  }
  console.log(describe(await unstarted.next()))
}

main()
