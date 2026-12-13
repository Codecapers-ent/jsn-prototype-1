//
// Exercises a small vector and matrix library: vector arithmetic through methods, conversion to
// numbers and strings, matrix products, transposes, determinants, inverses, a linear system,
// Fibonacci numbers from matrix powers, generators over rows and entries, and the errors for
// sizes that do not fit.
//

import { Vector } from "./lib/vector.js"
import { Matrix } from "./lib/matrix.js"
import { formatNumber } from "./lib/format.js"

//
// Prints the title and then the matrix, indented.
//
function printMatrix(title, matrix) {
  console.log(`${title}:`)
  for (const line of String(matrix).split("\n")) {
    console.log(`  ${line}`)
  }
}

const u = new Vector(1, 2, 3)
const v = new Vector(4, -5, 6)
console.log(`u = ${u}, v = ${v}`)
console.log(`u + v = ${u.plus(v)}, u - v = ${u.minus(v)}, 2u = ${u.times(2)}`)
console.log(`u . v = ${u.dot(v)}, u x v = ${u.cross(v)}`)
console.log(`|(3, 4)| = ${+new Vector(3, 4)}`)
console.log(`but + with a number joins the text: ${new Vector(6, 8) + 0}`)
console.log(`|u| = ${formatNumber(Number(u), 6)}`)
const [x, y, ...others] = v
console.log(`destructured: x ${x}, y ${y}, others ${others.length}, spread max ${Math.max(...v)}`)
console.log(`u x v is perpendicular to both: ${u.cross(v).dot(u) === 0 && u.cross(v).dot(v) === 0}`)
console.log(`equal vectors: ${u.equals(new Vector(1, 2, 3))}`)
console.log(`frozen components: ${Object.isFrozen(u.components)}`)

const a = Matrix.fromRows([
  [2, 1, -1],
  [-3, -1, 2],
  [-2, 1, 2],
])
const b = Matrix.fromRows([
  [1, 2],
  [0, 1],
  [4, 0],
])
console.log("")
printMatrix("A", a)
printMatrix("B", b)
printMatrix("A B", a.times(b))
printMatrix("B transposed", b.transpose())
printMatrix("A + A", a.plus(a))
printMatrix("A times 0.5", a.times(0.5))
console.log(`det A = ${formatNumber(a.determinant())}`)
printMatrix("inverse of A", a.inverse())
const isInverse = a.times(a.inverse()).approximatelyEquals(Matrix.identity(3))
console.log(`A times its inverse is the identity: ${isInverse}`)
const solution = a.solve(new Vector(8, -11, -3))
console.log(`A x = (8, -11, -3) gives x = ${solution}`)
console.log(`A x is back to ${a.times(solution)}`)

const rotation = Matrix.fromRows([
  [0, -1],
  [1, 0],
])
console.log("")
console.log(`a quarter turn of (1, 0): ${rotation.times(new Vector(1, 0))}`)
const isFullTurn = rotation.power(4).approximatelyEquals(Matrix.identity(2))
console.log(`four quarter turns are the identity: ${isFullTurn}`)

const fibonacci = Matrix.fromRows([
  [1, 1],
  [1, 0],
])
const fibonacciNumbers = []
for (const exponent of [1, 2, 3, 10, 20, 40, 70]) {
  fibonacciNumbers.push(`F(${exponent}) = ${fibonacci.power(exponent).at(0, 1)}`)
}
console.log(fibonacciNumbers.join(", "))

console.log("")
const hilbert = new Matrix(3, 3, (row, column) => 1 / (row + column + 1))
printMatrix("Hilbert matrix of 3", hilbert)
console.log(`its determinant: ${hilbert.determinant().toExponential(4)}`)
const diagonal = [...hilbert.entries()]
  .filter(([row, column]) => row === column)
  .map(([, , value]) => formatNumber(value))
console.log(`its diagonal from the entries generator: ${diagonal.join(", ")}`)
const ones = new Vector(1, 1, 1)
const columnSums = [...hilbert.columnVectors()].map((column) => formatNumber(column.dot(ones)))
console.log(`its column sums: ${columnSums.join(", ")}`)

console.log("")
const singular = Matrix.fromRows([
  [1, 2],
  [2, 4],
])
console.log(`det of a singular matrix: ${singular.determinant()}`)
for (const [description, step] of [
  ["inverse of a singular matrix", () => singular.inverse()],
  ["A times A transposed with B", () => a.times(b.transpose())],
  ["A plus B", () => a.plus(b)],
  ["determinant of B", () => b.determinant()],
  ["cross product in 2 dimensions", () => new Vector(1, 2).cross(new Vector(3, 4))],
  ["vectors of different sizes", () => u.plus(new Vector(1, 2))],
  ["rows of different lengths", () => Matrix.fromRows([[1, 2], [3]])],
  ["a matrix of 0 rows", () => new Matrix(0, 2, () => 0)],
]) {
  try {
    step()
    console.log(`${description}: worked`)
  } catch (error) {
    console.log(`${description}: ${error.name}: ${error.message}`)
  }
}
