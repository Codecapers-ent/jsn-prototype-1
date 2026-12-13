//
// Holds a grid of live and dead cells in a typed array and computes the next generation of
// Conway's Game of Life. The edges wrap around, so a pattern that leaves one side comes back on
// the other.
//

//
// The offsets of the eight neighbours of a cell, as [row, column] pairs.
//
const neighbourOffsets = [
  [-1, -1],
  [-1, 0],
  [-1, 1],
  [0, -1],
  [0, 1],
  [1, -1],
  [1, 0],
  [1, 1],
]

//
// A grid of cells that wraps around at its edges.
//
export class Grid {
  //
  // The number of rows.
  //
  rows

  //
  // The number of columns.
  //
  columns

  //
  // One byte per cell, row after row: 1 for live, 0 for dead.
  //
  cells

  //
  // Creates a grid of dead cells.
  //
  constructor(rows, columns) {
    this.rows = rows
    this.columns = columns
    this.cells = new Uint8Array(rows * columns)
  }

  //
  // Returns the index in cells of the cell, wrapping rows and columns that fall outside the grid.
  //
  indexOf(row, column) {
    const wrappedRow = ((row % this.rows) + this.rows) % this.rows
    const wrappedColumn = ((column % this.columns) + this.columns) % this.columns
    return wrappedRow * this.columns + wrappedColumn
  }

  //
  // Returns whether the cell is live.
  //
  isAlive(row, column) {
    return this.cells[this.indexOf(row, column)] === 1
  }

  //
  // Makes the cell live or dead.
  //
  set(row, column, alive) {
    this.cells[this.indexOf(row, column)] = Number(alive)
  }

  //
  // Yields the [row, column] of each live neighbour of the cell.
  //
  *liveNeighbours(row, column) {
    for (const [rowOffset, columnOffset] of neighbourOffsets) {
      if (this.isAlive(row + rowOffset, column + columnOffset)) {
        yield [row + rowOffset, column + columnOffset]
      }
    }
  }

  //
  // Returns the number of live neighbours of the cell.
  //
  countNeighbours(row, column) {
    return [...this.liveNeighbours(row, column)].length
  }

  //
  // Returns a new grid with the next generation: a live cell with two or three live neighbours
  // lives on, a dead cell with exactly three comes alive, and every other cell is dead.
  //
  step() {
    const next = new Grid(this.rows, this.columns)
    for (let row = 0; row < this.rows; row += 1) {
      for (let column = 0; column < this.columns; column += 1) {
        const neighbours = this.countNeighbours(row, column)
        if (this.isAlive(row, column)) {
          next.set(row, column, neighbours === 2 || neighbours === 3)
        } else {
          next.set(row, column, neighbours === 3)
        }
      }
    }
    return next
  }

  //
  // The number of live cells.
  //
  get population() {
    return this.cells.reduce((total, cell) => total + cell, 0)
  }

  //
  // Returns a key that is equal for two grids with the same live cells, so a run can find a
  // generation it has seen before.
  //
  key() {
    return this.cells.join("")
  }

  //
  // Returns the smallest [top, left, bottom, right] box that holds every live cell, or undefined
  // when no cell is live.
  //
  boundingBox() {
    let box
    for (let row = 0; row < this.rows; row += 1) {
      for (let column = 0; column < this.columns; column += 1) {
        if (!this.isAlive(row, column)) {
          continue
        }
        if (box === undefined) {
          box = [row, column, row, column]
        } else {
          box = [
            Math.min(box[0], row),
            Math.min(box[1], column),
            Math.max(box[2], row),
            Math.max(box[3], column),
          ]
        }
      }
    }
    return box
  }
}
