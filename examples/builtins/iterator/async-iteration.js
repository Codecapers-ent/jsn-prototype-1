//
// Async iteration: async generators, for await over async and sync iterables, and closing an async
// iterator early.
//

async function* fetchPages() {
  try {
    for (let page = 1; page <= 3; page++) {
      await new Promise((resolve) => setTimeout(resolve, 5))
      yield { page, items: [page * 10, page * 10 + 1] }
    }
  } finally {
    console.log("pages closed")
  }
}

for await (const { page, items } of fetchPages()) {
  console.log("page " + page + ": " + items.join(","))
}

for await (const value of [Promise.resolve("one"), "two", Promise.resolve("three")]) {
  console.log(value)
}

for await (const { page } of fetchPages()) {
  console.log("stopping at page " + page)
  break
}

const pages = fetchPages()
console.log(Object.prototype.toString.call(pages), typeof pages[Symbol.asyncIterator])
const first = await pages.next()
console.log(first.value.page, first.done)
console.log(JSON.stringify(await pages.return("done early")))
console.log(JSON.stringify(await pages.next()))

const manual = {
  [Symbol.asyncIterator]() {
    let count = 0
    return {
      next: () => Promise.resolve(count < 2 ? { value: ++count, done: false } : { done: true }),
    }
  },
}
for await (const value of manual) {
  console.log("manual " + value)
}

// yield* over a sync iterator closes it when a value it yields is a rejected promise.
{
  const source = {
    [Symbol.iterator]() {
      return {
        next: () => ({ value: Promise.reject(new Error("rejected value")), done: false }),
        return() {
          console.log("sync iterator closed")
          return {}
        },
      }
    },
  }
  async function* delegate() {
    yield* source
  }
  delegate()
    .next()
    .catch((error) => console.log("next rejected: " + error.message))
}
