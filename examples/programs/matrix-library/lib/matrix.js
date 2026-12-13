//
// A matrix of numbers stored row after row in a Float64Array, with products, transposes,
// determinants, inverses and solving of linear systems by Gaussian elimination with partial
// pivoting. Generators walk its rows, columns and entries.
//

import { Vector } from "./vector.js"
import { formatNumber } from "./format.js"

//
// The largest absolute value elimination treats as zero, so a matrix that is singular apart from
// rounding counts as singular.
//
const epsilon = 1e-12

//
// An immutable matrix.
//
export class Matrix {
  //
  // The number of rows.
  //
  rows

  //
  // The number of columns.
  //
  columns

  //
  // The values row after row.
  //
  #values

  //
  // Creates a matrix of the size whose value at each row and column is valueAt(row, column).
  //
  constructor(rows, columns, valueAt) {
    if (!Number.isInteger(rows) || !Number.isInteger(columns) || rows < 1 || columns < 1) {
      throw new RangeError(`a matrix cannot be ${rows} by ${columns}`)
    }
    this.rows = rows
    this.columns = columns
    this.#values = new Float64Array(rows * columns)
    for (let row = 0; row < rows; row += 1) {
      for (let column = 0; column < columns; column += 1) {
        this.#values[row * columns + column] = valueAt(row, column)
      }
    }
  }

  //
  // Creates a matrix from an array of rows. Throws a RangeError when the rows differ in length.
  //
  static fromRows(rowArrays) {
    const columns = rowArrays[0].length
    if (rowArrays.some((row) => row.length !== columns)) {
      throw new RangeError("every row must have the same length")
    }
    return new Matrix(rowArrays.length, columns, (row, column) => rowArrays[row][column])
  }

  //
  // Creates the identity matrix of the size.
  //
  static identity(size) {
    return new Matrix(size, size, (row, column) => Number(row === column))
  }

  //
  // The size as rows x columns, for error messages.
  //
  get size() {
    return `${this.rows}x${this.columns}`
  }

  //
  // Returns the value at the row and column.
  //
  at(row, column) {
    return this.#values[row * this.columns + column]
  }

  //
  // Yields each row as an array.
  //
  *rowArrays() {
    for (let row = 0; row < this.rows; row += 1) {
      yield Array.from(this.#values.subarray(row * this.columns, (row + 1) * this.columns))
    }
  }

  //
  // Yields each column as a Vector.
  //
  *columnVectors() {
    for (let column = 0; column < this.columns; column += 1) {
      const values = []
      for (let row = 0; row < this.rows; row += 1) {
        values.push(this.at(row, column))
      }
      yield new Vector(...values)
    }
  }

  //
  // Yields [row, column, value] for every entry, row after row.
  //
  *entries() {
    for (let row = 0; row < this.rows; row += 1) {
      for (let column = 0; column < this.columns; column += 1) {
        yield [row, column, this.at(row, column)]
      }
    }
  }

  //
  // Returns the sum of this matrix and the other.
  //
  plus(other) {
    if (other.rows !== this.rows || other.columns !== this.columns) {
      throw new RangeError(`cannot add a ${other.size} matrix to a ${this.size} one`)
    }
    return new Matrix(this.rows, this.columns, (row, column) => {
      return this.at(row, column) + other.at(row, column)
    })
  }

  //
  // Returns this matrix times a number, a Vector or another matrix.
  //
  times(other) {
    if (typeof other === "number") {
      return new Matrix(this.rows, this.columns, (row, column) => this.at(row, column) * other)
    }
    if (other instanceof Vector) {
      const product = this.times(new Matrix(other.dimension, 1, (row) => other.components[row]))
      return new Vector(...product.columnVectors().next().value)
    }
    if (other.rows !== this.columns) {
      throw new RangeError(`cannot multiply a ${this.size} matrix by a ${other.size} one`)
    }
    return new Matrix(this.rows, other.columns, (row, column) => {
      let sum = 0
      for (let index = 0; index < this.columns; index += 1) {
        sum += this.at(row, index) * other.at(index, column)
      }
      return sum
    })
  }

  //
  // Returns the transpose.
  //
  transpose() {
    return new Matrix(this.columns, this.rows, (row, column) => this.at(column, row))
  }

  //
  // Returns this square matrix to the power of a whole number of at least 0, by squaring.
  //
  power(exponent) {
    let result = Matrix.identity(this.rows)
    let base = this
    let remaining = exponent
    while (remaining > 0) {
      if (remaining % 2 === 1) {
        result = result.times(base)
      }
      base = base.times(base)
      remaining = Math.floor(remaining / 2)
    }
    return result
  }

  //
  // Reduces the square matrix beside the right-hand columns by Gaussian elimination with partial
  // pivoting. Returns the determinant and the right-hand columns after the reduction, which hold
  // the solution, or a determinant of 0 when the matrix is singular.
  //
  #eliminate(rightHandSide) {
    if (this.rows !== this.columns) {
      throw new RangeError(`a ${this.rows}x${this.columns} matrix is not square`)
    }
    const size = this.rows
    const left = [...this.rowArrays()]
    const right = [...rightHandSide.rowArrays()]
    let determinant = 1
    for (let pivotColumn = 0; pivotColumn < size; pivotColumn += 1) {
      let pivotRow = pivotColumn
      for (let row = pivotColumn + 1; row < size; row += 1) {
        if (Math.abs(left[row][pivotColumn]) > Math.abs(left[pivotRow][pivotColumn])) {
          pivotRow = row
        }
      }
      if (Math.abs(left[pivotRow][pivotColumn]) < epsilon) {
        return {
          determinant: 0,
          solution: undefined,
        }
      }
      if (pivotRow !== pivotColumn) {
        ;[left[pivotRow], left[pivotColumn]] = [left[pivotColumn], left[pivotRow]]
        ;[right[pivotRow], right[pivotColumn]] = [right[pivotColumn], right[pivotRow]]
        determinant = -determinant
      }
      const pivot = left[pivotColumn][pivotColumn]
      determinant *= pivot
      for (let column = 0; column < size; column += 1) {
        left[pivotColumn][column] /= pivot
      }
      right[pivotColumn] = right[pivotColumn].map((value) => value / pivot)
      for (let row = 0; row < size; row += 1) {
        if (row === pivotColumn) {
          continue
        }
        const factor = left[row][pivotColumn]
        for (let column = 0; column < size; column += 1) {
          left[row][column] -= factor * left[pivotColumn][column]
        }
        right[row] = right[row].map((value, column) => value - factor * right[pivotColumn][column])
      }
    }
    return {
      determinant,
      solution: Matrix.fromRows(right),
    }
  }

  //
  // Returns the determinant of the square matrix.
  //
  determinant() {
    return this.#eliminate(new Matrix(this.rows, 1, () => 0)).determinant
  }

  //
  // Returns the inverse of the square matrix. Throws a RangeError when it is singular.
  //
  inverse() {
    const { solution } = this.#eliminate(Matrix.identity(this.rows))
    if (solution === undefined) {
      throw new RangeError("a singular matrix has no inverse")
    }
    return solution
  }

  //
  // Returns the Vector x for which this matrix times x is the vector b. Throws a RangeError when
  // the matrix is singular.
  //
  solve(vector) {
    const column = new Matrix(vector.dimension, 1, (row) => vector.components[row])
    const { solution } = this.#eliminate(column)
    if (solution === undefined) {
      throw new RangeError("a singular system has no single solution")
    }
    return solution.columnVectors().next().value
  }

  //
  // Returns whether every value is within the tolerance of the other matrix's value.
  //
  approximatelyEquals(other, tolerance = 1e-9) {
    if (other.rows !== this.rows || other.columns !== this.columns) {
      return false
    }
    for (const [row, column, value] of this.entries()) {
      if (Math.abs(value - other.at(row, column)) > tolerance) {
        return false
      }
    }
    return true
  }

  //
  // Returns the matrix as lines of right-aligned columns.
  //
  toString() {
    const cells = [...this.rowArrays()].map((row) => row.map((value) => formatNumber(value)))
    const width = Math.max(...cells.flat().map((cell) => cell.length))
    const lines = cells.map((row) => `[ ${row.map((cell) => cell.padStart(width)).join("  ")} ]`)
    return lines.join("\n")
  }
}
