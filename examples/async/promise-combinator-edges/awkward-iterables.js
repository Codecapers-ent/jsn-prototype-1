//
// Passes Promise.all arguments that fail while they are read. A combinator never throws: an
// iterable whose next() throws, a getter of Symbol.iterator that throws and an argument that is
// not iterable all give a rejected promise. On a subclass whose resolve is not callable,
// Promise.all rejects with a TypeError before it opens the iterator. When resolve throws for one
// value, Promise.all closes the iterator, calling its return method, and rejects with that error.
//

//
// Awaits a promise and prints how it settled, after the label. A TypeError is printed by its
// name alone, since its message is the engine's own wording.
//
async function report(label, promise) {
  try {
    console.log(`${label}: fulfilled with ${JSON.stringify(await promise)}`)
  } catch (error) {
    if (error instanceof TypeError) {
      console.log(`${label}: rejected with a TypeError`)
      return
    }
    console.log(`${label}: rejected with ${error.name}: ${error.message}`)
  }
}

//
// Returns an iterable that logs when it is opened, read and closed, and yields 1 forever.
//
function loggedIterable(label) {
  return {
    [Symbol.iterator]() {
      console.log(`${label}: iterator opened`)
      return {
        next() {
          console.log(`${label}: next called`)
          return { value: 1, done: false }
        },
        return() {
          console.log(`${label}: return called`)
          return {}
        },
      }
    },
  }
}

const throwingNext = {
  [Symbol.iterator]() {
    return {
      next() {
        throw new Error("next failed")
      },
    }
  },
}
let result = Promise.all(throwingNext)
console.log("Promise.all with a throwing next() returned without throwing")
await report("throwing next()", result)

const throwingGetter = {
  get [Symbol.iterator]() {
    throw new Error("getter failed")
  },
}
await report("throwing Symbol.iterator getter", Promise.all(throwingGetter))

result = Promise.all(42)
console.log("Promise.all(42) returned without throwing")
await report("not iterable", result)

class NoResolve extends Promise {}
NoResolve.resolve = "not a function"
await report("resolve not callable", Promise.all.call(NoResolve, loggedIterable("first")))

class ThrowingResolve extends Promise {}
ThrowingResolve.resolve = () => {
  throw new Error("resolve failed")
}
await report("resolve throws", Promise.all.call(ThrowingResolve, loggedIterable("second")))
