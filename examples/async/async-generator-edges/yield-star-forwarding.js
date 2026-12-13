//
// Shows that `yield*` in an async generator passes the outer generator's return() and throw()
// calls on to a hand-written async iterator, and that when the inner iterator has no throw method,
// the outer throw() calls the inner return() to close it and rejects with a TypeError.
//

//
// Makes an async iterable whose iterator counts up and prints each return() and throw() call it
// gets. With withThrow false, the iterator has no throw method.
//
function counter(name, withThrow) {
  return {
    [Symbol.asyncIterator]() {
      let value = 0
      const iterator = {
        async next() {
          value += 1
          return { value, done: false }
        },
        async return(returned) {
          console.log(`${name}: inner return called with ${returned}`)
          return { value: returned, done: true }
        },
      }
      if (withThrow) {
        iterator.throw = async (thrown) => {
          console.log(`${name}: inner throw called with ${thrown}`)
          return { value: "recovered", done: false }
        }
      }
      return iterator
    },
  }
}

//
// Delegates to the given iterable and prints whether the delegation ended normally.
//
async function* outer(iterable) {
  const result = yield* iterable
  console.log(`yield* finished with ${result}`)
}

const forReturn = outer(counter("first", true))
console.log(JSON.stringify(await forReturn.next()))
console.log(JSON.stringify(await forReturn.return("stop")))

const forThrow = outer(counter("second", true))
console.log(JSON.stringify(await forThrow.next()))
console.log(JSON.stringify(await forThrow.throw("oops")))
console.log(JSON.stringify(await forThrow.return("done")))

const noThrow = outer(counter("third", false))
console.log(JSON.stringify(await noThrow.next()))
try {
  await noThrow.throw("oops")
} catch (error) {
  console.log(`outer throw() rejects with ${error.constructor.name}`)
}
console.log(JSON.stringify(await noThrow.next()))
