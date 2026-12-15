//
// AsyncIterator.prototype[Symbol.asyncDispose] calls an async iterator's `return` method and
// waits for it, so an async generator can be closed early by an AsyncDisposableStack.
//

async function* lines() {
  try {
    yield "first"
    yield "second"
  } finally {
    console.log("async generator closed")
  }
}

const reader = lines()
console.log((await reader.next()).value)
console.log(await reader[Symbol.asyncDispose]())
console.log(await reader.next())

const stack = new AsyncDisposableStack()
const second = stack.use(lines())
console.log((await second.next()).value)
await stack.disposeAsync()

const AsyncIteratorPrototype = Object.getPrototypeOf(Object.getPrototypeOf(lines.prototype))
const custom = Object.create(AsyncIteratorPrototype)
custom.return = (value) => {
  console.log("return called with", value)
  return Promise.reject(new Error("could not close"))
}
await custom[Symbol.asyncDispose]().catch((error) => console.log(error.message))
console.log(await Object.create(AsyncIteratorPrototype)[Symbol.asyncDispose]())
const method = AsyncIteratorPrototype[Symbol.asyncDispose]
console.log(method.name, method.length)
