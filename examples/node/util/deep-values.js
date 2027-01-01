//
// Printing a value nested more deeply than the stack allows stops at the object where the stack
// runs out and says so, in place of ending the program.
//
import { inspect } from "node:util"

function nest(wrap) {
  let value = 1
  for (let index = 0; index < 100000; index++) {
    value = wrap(value)
  }
  return value
}

const interrupted = /\[([A-Za-z]+): Inspection interrupted prematurely\. Maximum call stack size exceeded\.\]/
class Box {
  constructor(value) {
    this.value = value
  }
}
const wraps = [
  (value) => ({ value }),
  (value) => [value],
  (value) => new Map([[1, value]]),
  (value) => new Set([value]),
  (value) => new Box(value),
]
for (const wrap of wraps) {
  const text = inspect(nest(wrap), { depth: Infinity })
  console.log(interrupted.exec(text)?.[1])
}
console.log(inspect(nest((value) => [value])))

// The same value prints again, and a deep value beside others leaves them whole.
console.log(inspect({ before: 1, deep: nest((value) => [value]), after: [1, 2] }, { depth: Infinity }).endsWith("after: [ 1, 2 ]\n}"))
