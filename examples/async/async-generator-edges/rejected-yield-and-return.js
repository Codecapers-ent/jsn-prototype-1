//
// Shows how an async generator treats promises at `yield` and at `return()`: yielding a rejected
// promise throws its reason into the generator at that yield, where a try/catch can catch it;
// return(promise) waits for the promise before it finishes the generator; and return(rejected)
// rejects with the reason.
//

//
// Yields a rejected promise inside a try, then yields what it caught.
//
async function* yieldsRejected() {
  try {
    yield Promise.reject(new Error("bad value"))
    console.log("not reached")
  } catch (error) {
    console.log(`caught inside the generator: ${error.message}`)
    yield "after the catch"
  }
}

const first = yieldsRejected()
console.log(JSON.stringify(await first.next()))
console.log(JSON.stringify(await first.next()))

//
// Yields 1, then 2, so return() can be called while it waits at a yield.
//
async function* counts() {
  yield 1
  yield 2
}

const second = counts()
console.log(JSON.stringify(await second.next()))
const later = new Promise((resolve) => setTimeout(() => resolve("late value"), 0))
console.log(JSON.stringify(await second.return(later)))
console.log(JSON.stringify(await second.next()))

const third = counts()
await third.next()
try {
  await third.return(Promise.reject(new Error("return refused")))
} catch (error) {
  console.log(`return(rejected) rejects: ${error.message}`)
}
console.log(JSON.stringify(await third.next()))
