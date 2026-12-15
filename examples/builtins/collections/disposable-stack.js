//
// DisposableStack collects clean-up work and runs it, last added first, when disposed: `use`
// for objects with a [Symbol.dispose] method, `adopt` for a value and a function that cleans it
// up, `defer` for a plain callback. `move` hands everything to a new stack.
//

const log = []

function openFile(name) {
  log.push(`open ${name}`)
  return {
    name,
    [Symbol.dispose]() {
      log.push(`close ${this.name}`)
    },
  }
}

const stack = new DisposableStack()
const file = stack.use(openFile("a.txt"))
stack.adopt(42, (value) => log.push(`release ${value}`))
stack.defer(() => log.push("deferred"))
stack.use(null)
console.log(file.name, stack.disposed)
stack.dispose()
console.log(stack.disposed, stack.dispose())
console.log(log.join(", "))

function setUp() {
  const local = new DisposableStack()
  local.defer(() => console.log("moved clean-up ran"))
  return local.move()
}
const kept = setUp()
console.log(kept.disposed, Object.getPrototypeOf(kept) === DisposableStack.prototype)
kept[Symbol.dispose]()

const done = new DisposableStack()
done.dispose()
for (const attempt of [
  () => done.use(openFile("b.txt")),
  () => new DisposableStack().use(1),
  () => new DisposableStack().use({}),
  () => new DisposableStack().defer("not callable"),
  () => DisposableStack(),
  () => DisposableStack.prototype.dispose.call({}),
]) {
  try {
    attempt()
  } catch (error) {
    console.log(error.name, error.message)
  }
}

console.log(Object.getOwnPropertyNames(DisposableStack.prototype).join(","))
console.log(DisposableStack.prototype[Symbol.dispose] === DisposableStack.prototype.dispose)
console.log(String(new DisposableStack()), new DisposableStack())
