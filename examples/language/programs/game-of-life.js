// Runs Conway's Game of Life on a small wrapping grid for a few generations.
class Grid {
  constructor(width, height, cells) {
    this.width = width
    this.height = height
    this.cells = cells ?? new Uint8Array(width * height)
  }

  static parse(lines) {
    const grid = new Grid(lines[0].length, lines.length)
    lines.forEach((line, row) => {
      ;[...line].forEach((character, column) => {
        grid.set(row, column, character === "#")
      })
    })
    return grid
  }

  get(row, column) {
    const wrappedRow = (row + this.height) % this.height
    const wrappedColumn = (column + this.width) % this.width
    return this.cells[wrappedRow * this.width + wrappedColumn]
  }

  set(row, column, alive) {
    this.cells[row * this.width + column] = alive ? 1 : 0
  }

  neighbours(row, column) {
    let count = 0
    for (let rowOffset = -1; rowOffset <= 1; rowOffset++) {
      for (let columnOffset = -1; columnOffset <= 1; columnOffset++) {
        if (rowOffset !== 0 || columnOffset !== 0) {
          count += this.get(row + rowOffset, column + columnOffset)
        }
      }
    }
    return count
  }

  step() {
    const next = new Grid(this.width, this.height)
    for (let row = 0; row < this.height; row++) {
      for (let column = 0; column < this.width; column++) {
        const count = this.neighbours(row, column)
        next.set(row, column, count === 3 || (count === 2 && this.get(row, column) === 1))
      }
    }
    return next
  }

  get population() {
    return this.cells.reduce((sum, cell) => sum + cell, 0)
  }

  toString() {
    const lines = []
    for (let row = 0; row < this.height; row++) {
      let line = ""
      for (let column = 0; column < this.width; column++) {
        line += this.get(row, column) ? "#" : "."
      }
      lines.push(line)
    }
    return lines.join("\n")
  }
}

let grid = Grid.parse([
  ".#......",
  "..#.....",
  "###.....",
  "........",
  "........",
  ".....##.",
  ".....##.",
  "........",
])
for (let generation = 0; generation <= 4; generation++) {
  console.log(`generation ${generation}, population ${grid.population}`)
  console.log(String(grid))
  grid = grid.step()
}
