//
// Shows how what an async function does becomes the state of its promise: a returned value
// fulfils it, a thrown value rejects it, a returned promise or thenable is adopted, and a throw
// before the first await still rejects the promise instead of throwing at the call.
//

//
// Formats a settled result from Promise.allSettled as one line.
//
function describe(label, result) {
  if (result.status === "fulfilled") {
    return `${label}: fulfilled with ${String(result.value)}`
  }
  const reason = result.reason
  if (reason instanceof Error) {
    return `${label}: rejected with ${reason.name} ${reason.message}`
  }
  return `${label}: rejected with ${String(reason)}`
}

const cases = [
  ["return a number", async () => 5],
  ["return nothing", async () => {}],
  ["return undefined explicitly", async () => undefined],
  ["throw an Error", async () => {
    throw new RangeError("out of range")
  }],
  ["throw a string", async () => {
    throw "a plain string"
  }],
  ["throw before the first await", async () => {
    throw new TypeError("thrown before any await")
    await null
  }],
  ["throw after an await", async () => {
    await null
    throw new Error("later")
  }],
  ["return a fulfilled promise", async () => Promise.resolve("adopted")],
  ["return a rejected promise", async () => Promise.reject(new Error("adopted rejection"))],
  ["return a thenable", async () => ({ then: (resolve) => resolve("from then") })],
  ["return a promise that waits", async () => new Promise((resolve) => {
    setTimeout(() => resolve("after a timer"), 5)
  })],
  ["await a rejection without catching", async () => {
    await Promise.reject(new SyntaxError("passed up"))
  }],
]

//
// Calls every case, checks that none throws at the call, and prints each settled state.
//
async function main() {
  const promises = cases.map(([label, run]) => {
    const promise = run()
    if (!(promise instanceof Promise)) {
      console.log(`${label}: did not return a promise`)
    }
    return promise
  })
  console.log(`every one of ${promises.length} calls returned a promise without throwing`)
  const results = await Promise.allSettled(promises)
  results.forEach((result, index) => {
    console.log(describe(cases[index][0], result))
  })

  const same = Promise.resolve("shared")
  const wrapper = (async () => same)()
  console.log("the returned promise is a new one:", wrapper !== same)
}

main()
