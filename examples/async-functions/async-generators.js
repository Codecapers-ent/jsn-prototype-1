//
// Defines async generators as declarations, expressions and methods, and drives them with
// for await, with next calls made all at once, with return and throw, and through yield* into
// another async generator and a sync iterable.
//

//
// Resolves with the value after the delay in milliseconds.
//
function wait(milliseconds, value) {
  return new Promise((resolve) => {
    setTimeout(() => resolve(value), milliseconds)
  })
}

//
// Yields the numbers from start up to end, one per wait, and prints when it stops.
//
async function* range(start, end) {
  try {
    for (let value = start; value <= end; value += 1) {
      yield await wait(1, value)
    }
  } finally {
    console.log(`  range ${start} to ${end} stops`)
  }
}

//
// Yields each value of the source that the test keeps.
//
const filter = async function* (source, test) {
  for await (const value of source) {
    if (test(value)) {
      yield value
    }
  }
}

//
// Yields from a sync array, then from another async generator, then a last value, and returns
// "done".
//
async function* combined() {
  yield* ["a", "b"]
  yield* range(1, 2)
  yield "last"
  return "done"
}

//
// Keeps a running total of the numbers sent to it with next, and yields the total each time.
//
async function* accumulator() {
  let total = 0
  while (true) {
    const value = yield total
    total += await value
  }
}

const feed = {
  items: ["x", "y", "z"],
  async *[Symbol.asyncIterator]() {
    for (const item of this.items) {
      yield item
    }
  },
}

//
// Drives each generator and prints what it yields.
//
async function main() {
  console.log("for await:")
  for await (const value of range(1, 3)) {
    console.log("  got", value)
  }

  console.log("filter:")
  const odd = []
  for await (const value of filter(range(1, 6), (number) => number % 2 === 1)) {
    odd.push(value)
  }
  console.log("  odd:", odd.join(" "))

  console.log("break ends the generator:")
  for await (const value of range(10, 20)) {
    if (value === 11) {
      break
    }
    console.log("  got", value)
  }

  console.log("yield*:")
  const iterator = combined()
  let step = await iterator.next()
  while (!step.done) {
    console.log("  got", step.value)
    step = await iterator.next()
  }
  console.log("  returned", step.value)

  console.log("next with values:")
  const totals = accumulator()
  await totals.next()
  for (const amount of [5, Promise.resolve(10), 20]) {
    const result = await totals.next(amount)
    console.log("  total", result.value)
  }
  console.log("  return:", JSON.stringify(await totals.return("closed")))
  console.log("  next after return:", JSON.stringify(await totals.next(1)))

  console.log("next calls queue up:")
  const queued = range(1, 2)
  const results = await Promise.all([queued.next(), queued.next(), queued.next()])
  console.log("  ", results.map((result) => JSON.stringify(result)).join(" "))

  console.log("throw into a generator:")
  const thrown = range(1, 5)
  await thrown.next()
  try {
    await thrown.throw(new Error("stop now"))
  } catch (error) {
    console.log("  the throw comes back:", error.message)
  }

  console.log("an iterable object with an async generator method:")
  for await (const item of feed) {
    console.log("  got", item)
  }
  console.log("tag:", Object.prototype.toString.call(range(0, 0)))
  console.log("constructor:", Object.getPrototypeOf(range).constructor.name)
}

main()
