//
// Loops with for await over async generators, over arrays of promises and plain values, over an
// object with its own Symbol.asyncIterator method, and over a sync iterable of promises. Each
// value is awaited in turn, so the loop prints in the array's order even when later promises
// settle first.
//

//
// Returns a promise that resolves to the value after the delay in milliseconds.
//
function resolveLater(milliseconds, value) {
  return new Promise((resolve) => {
    setTimeout(() => {
      console.log(`  ${value} settled`)
      resolve(value)
    }, milliseconds)
  })
}

//
// Yields the pages of a simulated paged list, one timer per page, so the loop reads them as they
// arrive.
//
async function* readPages(pageCount) {
  for (let page = 1; page <= pageCount; page += 1) {
    const rows = await resolveLater(5, `page ${page}`)
    yield rows
  }
}

//
// Builds an object whose Symbol.asyncIterator method returns a hand-written iterator, so for await
// works on any object with that method, not only on generators.
//
function countdown(start) {
  return {
    [Symbol.asyncIterator]() {
      let current = start
      return {
        next() {
          if (current === 0) {
            return Promise.resolve({
              value: undefined,
              done: true,
            })
          }
          current -= 1
          return Promise.resolve({
            value: current + 1,
            done: false,
          })
        },
      }
    },
  }
}

//
// Runs each loop in turn.
//
async function main() {
  console.log("async generator:")
  for await (const page of readPages(3)) {
    console.log(`read ${page}`)
  }

  console.log("array of promises and values:")
  const quick = resolveLater(10, "quick")
  const slow = resolveLater(60, "slow")
  const mixed = [slow, "plain", quick]
  for await (const value of mixed) {
    console.log(`got ${value}`)
  }

  console.log("custom async iterator:")
  const counted = []
  for await (const value of countdown(4)) {
    counted.push(value)
  }
  console.log(`counted down ${counted.join(", ")}`)

  console.log("set of promises:")
  const set = new Set([Promise.resolve("one"), Promise.resolve("two")])
  for await (const value of set) {
    console.log(`got ${value}`)
  }

  console.log("destructuring in the loop head:")
  const pairs = [Promise.resolve(["key", 1]), ["other", 2]]
  for await (const [key, value] of pairs) {
    console.log(`${key} = ${value}`)
  }

  console.log("rejection in the middle:")
  try {
    for await (const value of [Promise.resolve("fine"), Promise.reject(new Error("broken"))]) {
      console.log(`got ${value}`)
    }
  } catch (error) {
    console.log(`the loop threw: ${error.message}`)
  }
}

main()
