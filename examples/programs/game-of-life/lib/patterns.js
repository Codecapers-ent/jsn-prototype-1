//
// Defines starting patterns as rows of text, # for a live cell and . for a dead one, and places
// them on grids.
//

import { Grid } from "./grid.js"

//
// The patterns by name: still lifes, oscillators and a spaceship.
//
export const patterns = {
  block: ["##", "##"],
  blinker: ["###"],
  toad: [".###", "###."],
  beacon: ["##..", "##..", "..##", "..##"],
  glider: [".#.", "..#", "###"],
}

//
// Returns a new grid of the size with the pattern's top left corner at the row and column.
// Throws a TypeError for a character other than # and .
//
export function placePattern(rows, columns, pattern, top, left) {
  const grid = new Grid(rows, columns)
  pattern.forEach((line, rowOffset) => {
    for (const [columnOffset, character] of [...line].entries()) {
      if (character !== "#" && character !== ".") {
        throw new TypeError(`unexpected character ${character} in a pattern`)
      }
      grid.set(top + rowOffset, left + columnOffset, character === "#")
    }
  })
  return grid
}
