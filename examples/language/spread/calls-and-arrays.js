// Spreads arrays, strings, sets and generators into calls and array literals.
function volume(width, height, depth) {
  return width * height * depth
}
const sizes = [2, 3, 4]
console.log(volume(...sizes))
console.log(Math.max(...[3, 17, 8]), Math.min(...[], 0))
console.log(volume(...[2], ...[5, 1]))

class Point {
  constructor(x, y, z = 0) {
    this.description = `(${x}, ${y}, ${z})`
  }
}
console.log("spread into new:", new Point(...[1, 2]).description, new Point(...[4], ...[5, 6]).description)

const front = ["a", "b"]
const back = ["y", "z"]
const joined = [...front, "middle", ...back]
console.log(joined)

const copy = [...joined]
copy.push("extra")
console.log(joined.length, copy.length)

console.log([..."hello"])
console.log([...new Set([3, 1, 3, 2, 1])])
console.log([...new Map([["k", 1]]).keys()])

function* countdown(from) {
  while (from > 0) {
    yield from--
  }
}
console.log([...countdown(5), "liftoff"])

const nested = [[1, 2], [3, 4]]
const shallow = [...nested]
shallow[0].push(99)
console.log("spread copies only the outer array:", nested[0])

function logAll(prefix, ...messages) {
  for (const message of messages) {
    console.log(prefix, message)
  }
}
const messages = ["started", "running", "stopped"]
logAll("[log]", ...messages)

const holes = [1, , 3]
console.log("holes become undefined:", [...holes])

try {
  volume(...42)
} catch (error) {
  console.log("spreading a number throws", error.name)
}
