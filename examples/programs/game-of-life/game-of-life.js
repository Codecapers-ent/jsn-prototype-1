//
// Runs Conway's Game of Life on small wrapping grids: prints a glider for several generations,
// finds the period of each oscillator, checks that still lifes stay still, and follows the glider
// until it comes back to where it started.
//

import { patterns, placePattern } from "./lib/patterns.js"
import { printSideBySide } from "./lib/render.js"

//
// Returns the generations of the grid from the first to `count`, the first included.
//
function generations(grid, count) {
  const result = [grid]
  for (let index = 1; index < count; index += 1) {
    result.push(result.at(-1).step())
  }
  return result
}

//
// Steps the grid until a generation repeats one seen before and returns the generation where the
// cycle starts and its length, or undefined after `limit` steps without a repeat.
//
function findCycle(grid, limit) {
  const seen = new Map()
  let current = grid
  for (let generation = 0; generation <= limit; generation += 1) {
    const key = current.key()
    if (seen.has(key)) {
      return {
        start: seen.get(key),
        period: generation - seen.get(key),
      }
    }
    seen.set(key, generation)
    current = current.step()
  }
  return undefined
}

console.log("A glider over five generations:")
const glider = placePattern(6, 6, patterns.glider, 0, 0)
const gliderGenerations = generations(glider, 5)
printSideBySide(
  gliderGenerations,
  gliderGenerations.map((grid, index) => `gen ${index}`),
)
console.log(`populations: ${gliderGenerations.map((grid) => grid.population).join(", ")}`)

console.log("")
console.log("Periods:")
for (const name of ["block", "blinker", "toad", "beacon", "glider"]) {
  const grid = placePattern(8, 8, patterns[name], 2, 2)
  const cycle = findCycle(grid, 100)
  const population = String(grid.population).padStart(2)
  const repeats = `repeats from generation ${cycle.start} every ${cycle.period}`
  console.log(`${name.padEnd(8)} population ${population}, ${repeats}`)
}

console.log("")
console.log("A toad and a beacon side by side for three generations:")
const toad = placePattern(6, 6, patterns.toad, 2, 1)
const beacon = placePattern(6, 6, patterns.beacon, 1, 1)
const toadGenerations = generations(toad, 3)
const beaconGenerations = generations(beacon, 3)
printSideBySide(
  [...toadGenerations, ...beaconGenerations],
  ["toad 0", "toad 1", "toad 2", "beacon 0", "beacon 1", "beacon 2"],
)

console.log("")
console.log("The glider's journey across a 6 by 6 grid that wraps:")
let traveller = glider
for (let generation = 0; generation <= 24; generation += 1) {
  if (generation % 4 === 0) {
    const [top, left, bottom, right] = traveller.boundingBox()
    const label = `gen ${String(generation).padStart(2)}`
    console.log(`${label}: box rows ${top}-${bottom}, columns ${left}-${right}`)
  }
  traveller = traveller.step()
}

console.log("")
console.log("A crowded grid dies down:")
const crowded = placePattern(5, 5, ["#####", "#####", "#####", "#####", "#####"], 0, 0)
console.log(`full grid: ${crowded.population} cells, next generation: ${crowded.step().population}`)
const lonely = placePattern(5, 5, ["#"], 2, 2)
console.log(`one cell: ${lonely.population}, next generation: ${lonely.step().population}`)
try {
  placePattern(3, 3, ["#x#"], 0, 0)
} catch (error) {
  console.log(`a bad pattern throws a ${error.name}: ${error.message}`)
}
