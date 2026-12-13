// Uses mutual recursion and backtracking: even and odd, permutations, Hanoi and eight queens.
function isEven(value) {
  return value === 0 ? true : isOdd(value - 1)
}
function isOdd(value) {
  return value === 0 ? false : isEven(value - 1)
}
console.log(isEven(10), isOdd(7), isEven(3))

function permutations(items) {
  if (items.length <= 1) {
    return [items]
  }
  const result = []
  items.forEach((item, position) => {
    const rest = [...items.slice(0, position), ...items.slice(position + 1)]
    for (const permutation of permutations(rest)) {
      result.push([item, ...permutation])
    }
  })
  return result
}
console.log(permutations(["a", "b", "c"]).map(permutation => permutation.join("")).join(" "))

const moves = []
function hanoi(disks, from, to, spare) {
  if (disks === 0) {
    return
  }
  hanoi(disks - 1, from, spare, to)
  moves.push(`${from}->${to}`)
  hanoi(disks - 1, spare, to, from)
}
hanoi(3, "A", "C", "B")
console.log(moves.length, "moves:", moves.join(" "))

function solveQueens(size) {
  const columns = []
  let solutions = 0
  let first = null
  function place(row) {
    if (row === size) {
      solutions++
      if (first === null) {
        first = [...columns]
      }
      return
    }
    for (let column = 0; column < size; column++) {
      const isSafe = columns.every((placed, placedRow) => placed !== column && Math.abs(placed - column) !== row - placedRow)
      if (isSafe) {
        columns.push(column)
        place(row + 1)
        columns.pop()
      }
    }
  }
  place(0)
  return { solutions, first }
}
const queens = solveQueens(8)
console.log("eight queens solutions:", queens.solutions)
for (const column of queens.first) {
  console.log(".".repeat(column) + "Q" + ".".repeat(7 - column))
}
