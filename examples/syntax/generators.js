// Generators: `yield` with and without a value, `yield*`, and `yield` inside expressions.
function* counter() {
  yield
  yield 1
  yield* [2, 3]
  const received = yield 4
  yield yield 5
  yield (yield)
  f(yield, yield 6)
  const array = [yield, yield 7]
  const object = { a: yield, [yield]: 8 }
  x = yield
  x = yield* inner()
  if (yield) {}
  return yield
}
function* lineAfterYield() {
  yield
  value
}
const object = {
  *method() { yield 1 },
  *[computedName]() {},
  async *asyncMethod() { yield* asyncSource() }
}
function* nestedFunctionsDoNotYield() {
  function inner() { return yield_ }
  const arrow = () => 1
  yield arrow
}
function notGenerator() { return yield_ }
