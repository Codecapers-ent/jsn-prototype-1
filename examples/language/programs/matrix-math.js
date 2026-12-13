// Multiplies, transposes and inverts matrices with a Matrix class, and solves a linear system.
class Matrix {
  constructor(rows) {
    this.rows = rows
  }

  static identity(size) {
    return new Matrix(Array.from({ length: size }, (unused, row) => Array.from({ length: size }, (unused2, column) => (row === column ? 1 : 0))))
  }

  get height() {
    return this.rows.length
  }

  get width() {
    return this.rows[0]?.length ?? 0
  }

  transpose() {
    return new Matrix(this.rows[0].map((unused, column) => this.rows.map(row => row[column])))
  }

  multiply(other) {
    if (this.width !== other.height) {
      throw new RangeError(`cannot multiply ${this.height}x${this.width} by ${other.height}x${other.width}`)
    }
    const result = []
    for (let row = 0; row < this.height; row++) {
      result.push([])
      for (let column = 0; column < other.width; column++) {
        let sum = 0
        for (let index = 0; index < this.width; index++) {
          sum += this.rows[row][index] * other.rows[index][column]
        }
        result[row].push(sum)
      }
    }
    return new Matrix(result)
  }

  determinant() {
    if (this.height === 1) {
      return this.rows[0][0]
    }
    let total = 0
    for (let column = 0; column < this.width; column++) {
      const minor = new Matrix(this.rows.slice(1).map(row => row.filter((unused, index) => index !== column)))
      total += (column % 2 === 0 ? 1 : -1) * this.rows[0][column] * minor.determinant()
    }
    return total
  }

  inverse() {
    const size = this.height
    const augmented = this.rows.map((row, index) => [...row, ...Matrix.identity(size).rows[index]])
    for (let column = 0; column < size; column++) {
      let pivot = column
      for (let row = column + 1; row < size; row++) {
        if (Math.abs(augmented[row][column]) > Math.abs(augmented[pivot][column])) {
          pivot = row
        }
      }
      if (augmented[pivot][column] === 0) {
        throw new Error("the matrix is singular")
      }
      ;[augmented[column], augmented[pivot]] = [augmented[pivot], augmented[column]]
      const divisor = augmented[column][column]
      augmented[column] = augmented[column].map(value => value / divisor)
      for (let row = 0; row < size; row++) {
        if (row !== column) {
          const factor = augmented[row][column]
          augmented[row] = augmented[row].map((value, index) => value - factor * augmented[column][index])
        }
      }
    }
    return new Matrix(augmented.map(row => row.slice(size)))
  }

  toString() {
    const cells = this.rows.map(row => row.map(value => (Object.is(Math.round(value * 1000) / 1000, -0) ? 0 : Math.round(value * 1000) / 1000).toString()))
    const width = Math.max(...cells.flat().map(cell => cell.length))
    return cells.map(row => "| " + row.map(cell => cell.padStart(width)).join(" ") + " |").join("\n")
  }
}

const first = new Matrix([[1, 2, 3], [4, 5, 6]])
const second = new Matrix([[7, 8], [9, 10], [11, 12]])
console.log("product:\n" + first.multiply(second))
console.log("transpose:\n" + first.transpose())
try {
  first.multiply(first)
} catch (error) {
  console.log(error.name + ": " + error.message)
}

const square = new Matrix([[2, -1, 0], [-1, 2, -1], [0, -1, 2]])
console.log("determinant:", square.determinant())
const inverse = square.inverse()
console.log("inverse:\n" + inverse)
console.log("check:\n" + square.multiply(inverse))

const coefficients = new Matrix([[3, 2, -1], [2, -2, 4], [-1, 0.5, -1]])
const constants = new Matrix([[1], [-2], [0]])
console.log("solution x, y, z:\n" + coefficients.inverse().multiply(constants))
try {
  new Matrix([[1, 2], [2, 4]]).inverse()
} catch (error) {
  console.log(error.message)
}
