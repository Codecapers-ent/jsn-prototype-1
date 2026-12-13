//
// Counts the turns of the microtask queue that each kind of await and return takes, against a
// ticker that prints one line per turn. Awaiting a native promise takes one turn and awaiting a
// thenable takes two. A then callback on the promise of an async function that returns a promise
// runs two turns later than on one that returns a plain value.
//

//
// Queues a chain of microtasks that prints "tick <n>" for each turn up to the count, so the other
// lines show between the ticks they ran after.
//
function startTicker(count) {
  let promise = Promise.resolve()
  for (let tick = 1; tick <= count; tick += 1) {
    promise = promise.then(() => {
      console.log(`tick ${tick}`)
    })
  }
}

//
// Awaits a promise that has already resolved.
//
async function awaitNativePromise() {
  await Promise.resolve("native")
  console.log("awaited a native promise")
}

//
// Awaits an object with a then method, which the await wraps in a new promise first.
//
async function awaitThenable() {
  const thenable = {
    then(resolve) {
      resolve("thenable")
    },
  }
  await thenable
  console.log("awaited a thenable")
}

//
// Returns a plain value, so the promise of the call fulfils right away.
//
async function returnValue() {
  return "plain value"
}

//
// Returns a promise, so the promise of the call adopts it through a then call of its own.
//
async function returnPromise() {
  return Promise.resolve("promise value")
}

startTicker(5)
awaitNativePromise()
awaitThenable()
returnValue().then((value) => {
  console.log(`returned ${value}`)
})
returnPromise().then((value) => {
  console.log(`returned ${value}`)
})
