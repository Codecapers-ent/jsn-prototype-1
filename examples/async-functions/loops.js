//
// Uses async functions in loops: await inside for, while and for of, for await over an array of
// promises and over an async iterable, map with an async callback and Promise.all, and forEach
// with an async callback, which does not wait for the callbacks.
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
// Squares the value after a microtask.
//
async function square(value) {
  await null
  return value * value
}

//
// An async iterable of pages, which loads each page after a wait.
//
const pages = {
  async *[Symbol.asyncIterator]() {
    for (let page = 1; page <= 3; page += 1) {
      yield await wait(1, `page ${page}`)
    }
  },
}

//
// Runs each kind of loop and prints what it collected.
//
async function main() {
  const fromFor = []
  for (let index = 1; index <= 4; index += 1) {
    fromFor.push(await square(index))
  }
  console.log("for:", fromFor.join(" "))

  let attempts = 0
  let value = 1
  while (value < 1000) {
    value = await square(value + 1)
    attempts += 1
  }
  console.log("while:", value, "after", attempts, "squares")

  const fromForOf = []
  for (const word of ["a", "b", "c"]) {
    fromForOf.push(await wait(1, word.toUpperCase()))
  }
  console.log("for of:", fromForOf.join(""))

  const delayed = [wait(30, "slow"), wait(1, "fast"), "plain"]
  const fromForAwait = []
  for await (const item of delayed) {
    fromForAwait.push(item)
  }
  console.log("for await over an array keeps its order:", fromForAwait.join(" "))

  for await (const page of pages) {
    console.log("for await over an async iterable:", page)
  }

  const mapped = await Promise.all([1, 2, 3].map(async (number) => {
    const squared = await square(number)
    return squared + 1
  }))
  console.log("map then Promise.all:", mapped.join(" "))

  const order = []
  ;[3, 2, 1].forEach(async (number) => {
    await wait(number * 150, null)
    order.push(number)
  })
  console.log("forEach returned with", order.length, "callbacks done")
  await wait(600, null)
  console.log("after a wait, forEach callbacks ended in the order", order.join(" "))

  let total = 0
  for (const number of [1, 2, 3, 4, 5, 6]) {
    if (number % 2 === 0) {
      continue
    }
    if (number > 4) {
      break
    }
    total += await square(number)
  }
  console.log("continue and break around await:", total)
}

main()
