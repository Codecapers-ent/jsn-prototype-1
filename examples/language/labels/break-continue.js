// Uses labelled break and continue to leave or skip outer loops and blocks.
const grid = [
  [1, 2, 3],
  [4, 5, 6],
  [7, 8, 9],
]

let foundAt = null
search: for (let row = 0; row < grid.length; row++) {
  for (let column = 0; column < grid[row].length; column++) {
    if (grid[row][column] === 5) {
      foundAt = [row, column]
      break search
    }
  }
}
console.log("found 5 at", foundAt)

const pairs = []
outer: for (let first = 1; first <= 3; first++) {
  for (let second = 1; second <= 3; second++) {
    if (second === first) {
      continue outer
    }
    pairs.push(`${first}${second}`)
  }
}
console.log("pairs before the diagonal:", pairs.join(" "))

block: {
  console.log("inside the labelled block")
  if (pairs.length > 0) {
    break block
  }
  console.log("never printed")
}
console.log("after the block")

let iterations = 0
loop: while (true) {
  iterations++
  switch (iterations) {
    case 3:
      break loop
    default:
      continue loop
  }
}
console.log("left the while from inside a switch after", iterations, "iterations")

let doCount = 0
counting: do {
  doCount++
  if (doCount < 5) {
    continue counting
  }
} while (doCount < 5)
console.log("do-while with a labelled continue:", doCount)

first: second: for (const value of [1, 2, 3]) {
  if (value === 2) {
    continue first
  }
  if (value === 3) {
    break second
  }
  console.log("two labels on one loop, value", value)
}
