// Type assertions, literal types and `as const`
//
// Everyday Types: `as`, angle-bracket-free assertions and literal unions are erased.

type Direction = "left" | "right"
const settings = { direction: "left", speed: 2 } as const
const raw: unknown = "42"
const parsed = Number(raw as string)
function move(direction: Direction, steps: number): string {
  return direction + ":" + steps
}
console.log(move(settings.direction, parsed + settings.speed))
