//
// Passes values down promise chains: each then callback gets the value the one before it
// returned, a callback that returns a promise or a thenable makes the chain wait for it, and two
// chains that start together take turns one callback at a time.
//

//
// Returns a promise that resolves to the value after the delay in milliseconds, so a chain can
// wait on a timer.
//
function delay(milliseconds, value) {
  return new Promise((resolve) => {
    setTimeout(() => {
      resolve(value)
    }, milliseconds)
  })
}

//
// Returns an object with a then method that calls back with the value, so the chain shows that it
// adopts the state of any thenable, not only of a promise.
//
function thenableOf(value) {
  return {
    then(onFulfilled) {
      console.log(`thenable called with a ${typeof onFulfilled}`)
      onFulfilled(value)
    },
  }
}

Promise.resolve(1)
  .then((value) => {
    console.log(`first then got ${value}`)
    return value + 1
  })
  .then((value) => {
    console.log(`second then got ${value}`)
    return delay(5, value * 10)
  })
  .then((value) => {
    console.log(`third then got ${value} after a timer`)
    return thenableOf(value + 5)
  })
  .then((value) => {
    console.log(`fourth then got ${value} from a thenable`)
  })

const left = Promise.resolve("left")
const right = Promise.resolve("right")
left
  .then((value) => {
    console.log(`${value} step 1`)
  })
  .then(() => {
    console.log("left step 2")
  })
  .then(() => {
    console.log("left step 3")
  })
right
  .then((value) => {
    console.log(`${value} step 1`)
  })
  .then(() => {
    console.log("right step 2")
  })
  .then(() => {
    console.log("right step 3")
  })

const shared = Promise.resolve("shared value")
shared.then((value) => {
  console.log(`first subscriber sees ${value}`)
})
shared.then((value) => {
  console.log(`second subscriber sees ${value}`)
})

const withResolvers = Promise.withResolvers()
withResolvers.promise.then((value) => {
  console.log(`withResolvers resolved with ${value}`)
})
withResolvers.resolve("the first value")
withResolvers.resolve("a second value that is ignored")

const passedThrough = Promise.resolve("kept")
  .then(undefined)
  .then(42)
passedThrough.then((value) => {
  console.log(`a then without a function passes the value on: ${value}`)
})

const outer = new Promise((resolve) => {
  resolve(Promise.resolve("inner value"))
})
outer.then((value) => {
  console.log(`a promise resolved with a promise takes its value: ${value}`)
})

console.log("the synchronous code ends before any callback runs")
