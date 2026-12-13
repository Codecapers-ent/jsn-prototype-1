//
// Draws grids as text, one line per row, and draws several generations side by side.
//

//
// Returns the lines of the grid, with # for a live cell and . for a dead one.
//
export function renderLines(grid) {
  const lines = []
  for (let row = 0; row < grid.rows; row += 1) {
    let line = ""
    for (let column = 0; column < grid.columns; column += 1) {
      if (grid.isAlive(row, column)) {
        line += "#"
      } else {
        line += "."
      }
    }
    lines.push(line)
  }
  return lines
}

//
// Prints the grids side by side with a gap between them, under their titles.
//
export function printSideBySide(grids, titles) {
  const width = grids[0].columns
  console.log(titles.map((title) => title.padEnd(width)).join("   ").trimEnd())
  const columns = grids.map(renderLines)
  for (let row = 0; row < grids[0].rows; row += 1) {
    console.log(columns.map((lines) => lines[row]).join("   "))
  }
}
