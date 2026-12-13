// Delegates to other generators and iterables with yield* and collects their return values.
function* inner() {
  yield "inner 1"
  yield "inner 2"
  return "inner result"
}

function* outer() {
  yield "outer start"
  const result = yield* inner()
  yield `inner returned: ${result}`
  yield* "ab"
  yield* [10, 20]
  yield* new Set(["set item"])
  yield "outer end"
}
for (const value of outer()) {
  console.log(value)
}

function* flatten(items) {
  for (const item of items) {
    if (Array.isArray(item)) {
      yield* flatten(item)
    } else {
      yield item
    }
  }
}
console.log([...flatten([1, [2, [3, [4]], 5], [[6]]])].join(","))

function* echo() {
  while (true) {
    const received = yield
    console.log("  echo received", received)
  }
}
function* wrapper() {
  yield* echo()
}
const delegating = wrapper()
delegating.next()
delegating.next("first")
delegating.next("second")
