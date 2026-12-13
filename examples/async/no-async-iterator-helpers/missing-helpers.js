//
// Shows that ES2025 has no async iterator helpers: there is no global AsyncIterator, and an async
// generator object has no map, filter or take method. Iterator.from does not throw for an async
// generator object: it has no Symbol.iterator method but has a next method, so Iterator.from wraps
// it as a sync iterator whose next returns the generator's promise, which the sync helpers cannot
// read values from. The async iterator prototype still has a Symbol.asyncIterator method that
// returns the object it is called on.
//

//
// Yields 1 and 2.
//
async function* numbers() {
  yield 1
  yield 2
}

const generator = numbers()
console.log(`typeof globalThis.AsyncIterator: ${typeof globalThis.AsyncIterator}`)
console.log(`"map" in generator: ${"map" in generator}`)
console.log(`"filter" in generator: ${"filter" in generator}`)
console.log(`"take" in generator: ${"take" in generator}`)

const wrapped = Iterator.from(generator)
console.log(`Iterator.from(async generator) is a sync iterator: ${wrapped instanceof Iterator}`)
const step = wrapped.next()
console.log(`its next() returns a promise: ${step instanceof Promise}`)
console.log(`the promise holds ${JSON.stringify(await step)}`)

const asyncIteratorPrototype = Object.getPrototypeOf(Object.getPrototypeOf(numbers.prototype))
const method = asyncIteratorPrototype[Symbol.asyncIterator]
console.log(`Symbol.asyncIterator method: ${typeof method}`)
console.log(`it returns its receiver: ${method.call(generator) === generator}`)
console.log(`for a plain object too: ${method.call(asyncIteratorPrototype) === asyncIteratorPrototype}`)
