//
// A value nested hundreds of levels deep prints every level when the depth option allows it, and
// stops at the depth limit otherwise.
//
import { inspect } from "node:util"

function nest(wrap) {
  let value = 1
  for (let index = 0; index < 300; index++) {
    value = wrap(value)
  }
  return value
}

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
  const value = nest(wrap)
  console.log(inspect(value, { depth: Infinity }))
  console.log(inspect({ before: 1, value, after: [1, 2] }))
}

// Every level of a chain linked both ways refers back to the level outside it.
const first = { name: "first" }
let last = first
for (let index = 0; index < 50; index++) {
  last.next = { previous: last }
  last = last.next
}
console.log(inspect(first, { depth: Infinity }))
