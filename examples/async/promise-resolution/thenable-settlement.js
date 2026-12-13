//
// Resolves promises with thenables that misbehave. Only the first call of resolve or reject
// counts: a thenable that resolves and then throws stays fulfilled, one that resolves twice
// keeps the first value, and one that resolves and then rejects stays fulfilled. A thenable that
// throws before resolving rejects the promise. Resolving with a thenable calls its then in a later
// job, never at once, which the order of the lines shows.
//

//
// Awaits a promise and prints how it settled, after the label.
//
async function report(label, promise) {
  try {
    console.log(`${label}: fulfilled with ${await promise}`)
  } catch (error) {
    console.log(`${label}: rejected with ${error.message}`)
  }
}

const resolveThenThrow = new Promise((resolve) => {
  resolve({
    then(onFulfilled) {
      onFulfilled("resolved first")
      throw new Error("thrown after resolving")
    },
  })
})

const resolveTwice = new Promise((resolve) => {
  resolve({
    then(onFulfilled) {
      onFulfilled("first value")
      onFulfilled("second value")
    },
  })
})

const resolveThenReject = new Promise((resolve) => {
  resolve({
    then(onFulfilled, onRejected) {
      onFulfilled("kept value")
      onRejected(new Error("ignored rejection"))
    },
  })
})

const throwFirst = new Promise((resolve) => {
  resolve({
    then() {
      throw new Error("thrown before resolving")
    },
  })
})

await report("resolve then throw", resolveThenThrow)
await report("resolve twice", resolveTwice)
await report("resolve then reject", resolveThenReject)
await report("throw before resolving", throwFirst)

console.log("resolving with a thenable")
const later = new Promise((resolve) => {
  resolve({
    then(onFulfilled) {
      console.log("the thenable's then runs")
      onFulfilled("done")
    },
  })
  console.log("resolve returned before then ran")
})
Promise.resolve().then(() => {
  console.log("a microtask queued after resolve")
})
console.log("the code after new Promise goes on")
console.log(`the promise fulfilled with ${await later}`)
