//
// Leaves for await loops early with break, return and throw, and shows that each one calls the
// iterator's return method, so a generator's finally block runs and a hand-written iterator can
// release what it holds.
//

//
// Yields numbers forever, printing from its finally block when the loop that reads it stops.
//
async function* numbersForever(label) {
  let value = 0
  try {
    while (true) {
      value += 1
      yield value
    }
  } finally {
    console.log(`${label}: the generator's finally runs after ${value} values`)
  }
}

//
// Builds an async iterable whose iterator prints when its return method is called.
//
function trackedIterable(label) {
  return {
    [Symbol.asyncIterator]() {
      let index = 0
      return {
        next() {
          index += 1
          return Promise.resolve({
            value: index,
            done: false,
          })
        },
        return() {
          console.log(`${label}: return was called after ${index} values`)
          return Promise.resolve({
            value: undefined,
            done: true,
          })
        },
      }
    },
  }
}

//
// Returns the first value above the limit, leaving the loop with return.
//
async function firstAbove(limit) {
  for await (const value of numbersForever("return")) {
    if (value > limit) {
      return value
    }
  }
  return -1
}

//
// Runs each way of leaving a loop.
//
async function main() {
  for await (const value of numbersForever("break")) {
    if (value === 3) {
      break
    }
  }
  console.log(`firstAbove returned ${await firstAbove(4)}`)
  try {
    for await (const value of numbersForever("throw")) {
      if (value === 2) {
        throw new Error("stop at two")
      }
    }
  } catch (error) {
    console.log(`caught: ${error.message}`)
  }
  for await (const value of trackedIterable("tracked")) {
    if (value === 5) {
      break
    }
  }
  outer: for (const round of [1, 2]) {
    for await (const value of numbersForever(`labelled continue in round ${round}`)) {
      if (value === round) {
        continue outer
      }
    }
  }
  const generator = numbersForever("manual")
  await generator.next()
  await generator.return("closed early")
  const afterClose = await generator.next()
  console.log(`after return, next gives done: ${afterClose.done}`)
}

main()
