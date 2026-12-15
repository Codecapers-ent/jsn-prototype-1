// typeof, in, instanceof and truthiness narrowing
//
// Narrowing: the checks that narrow a type are ordinary JavaScript and run as written.

type Fish = { swim: () => string }
type Bird = { fly: () => string }

function move(animal: Fish | Bird): string {
  if ("swim" in animal) return animal.swim()
  return animal.fly()
}

function format(value: string | number | Date | null): string {
  if (value === null) return "null"
  if (typeof value === "string") return value.trim()
  if (value instanceof Date) return value.toISOString().slice(0, 4)
  return value.toFixed(2)
}

console.log(move({ swim: () => "swims" }), move({ fly: () => "flies" }))
console.log(format("  a "), format(1.5), format(new Date(Date.UTC(2026, 0))), format(null))
