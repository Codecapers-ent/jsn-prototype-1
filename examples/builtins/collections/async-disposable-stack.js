//
// AsyncDisposableStack is DisposableStack for clean-up that takes time: disposeAsync calls each
// resource's [Symbol.asyncDispose] (or [Symbol.dispose]), last added first, and waits for what
// it returns before it goes on. Errors are collected into SuppressedErrors.
//

const log = []

function connect(name, delay) {
  log.push(`connect ${name}`)
  return {
    async [Symbol.asyncDispose]() {
      await new Promise((resolve) => setTimeout(resolve, delay))
      log.push(`closed ${name}`)
    },
  }
}

const stack = new AsyncDisposableStack()
stack.use(connect("database", 10))
stack.use(connect("cache", 1))
stack.use({
  [Symbol.dispose]() {
    log.push("sync clean-up")
  },
})
stack.adopt("lock", async (name) => log.push(`released ${name}`))
stack.defer(() => log.push("deferred"))
stack.use(null)

const finished = stack.disposeAsync()
console.log(finished instanceof Promise, stack.disposed)
await finished
console.log(log.join(", "))
console.log(await stack.disposeAsync())

const failing = new AsyncDisposableStack()
failing.defer(async () => {
  throw new Error("first")
})
failing.defer(() => {
  throw new Error("second")
})
try {
  await failing.disposeAsync()
} catch (error) {
  console.log(error.name, error.error.message, error.suppressed.message)
}

const order = []
const quick = new AsyncDisposableStack()
quick.defer(() => order.push("callback"))
quick.disposeAsync().then(() => order.push("settled"))
await Promise.resolve().then(() => order.push("tick 1")).then(() => order.push("tick 2"))
console.log(order.join(", "))

const moved = new AsyncDisposableStack()
moved.defer(() => console.log("moved clean-up ran"))
const holder = moved.move()
console.log(moved.disposed, holder.disposed)
await holder[Symbol.asyncDispose]()

for (const attempt of [
  () => AsyncDisposableStack(),
  () => new AsyncDisposableStack().use(5),
  () => new AsyncDisposableStack().use({ [Symbol.asyncDispose]: 1 }),
  () => new AsyncDisposableStack().adopt(1, {}),
  () => holder.defer(() => {}),
]) {
  try {
    attempt()
  } catch (error) {
    console.log(error.name, error.message)
  }
}
await AsyncDisposableStack.prototype.disposeAsync.call({}).catch((error) => console.log(error.message))
console.log(Object.getOwnPropertyNames(AsyncDisposableStack.prototype).join(","))
console.log(String(new AsyncDisposableStack()), new AsyncDisposableStack())
