// Union types, type aliases and interfaces
//
// Everyday Types: `type` and `interface` declarations are erased.

type Id = number | string
interface Point {
  x: number
  y: number
  label?: string
}

function printId(id: Id): string {
  return typeof id === "string" ? id.toUpperCase() : id.toFixed(1)
}

const point: Point = { x: 3, y: 4 }
console.log(printId(7), printId("ab"), Math.hypot(point.x, point.y), point.label ?? "none")
