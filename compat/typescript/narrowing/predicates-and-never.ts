// Type predicates, discriminated unions and exhaustiveness with never
//
// Narrowing: `value is T` and a `never` check are erased.

interface Circle { kind: "circle"; radius: number }
interface Square { kind: "square"; side: number }
type Shape = Circle | Square

function isCircle(shape: Shape): shape is Circle {
  return shape.kind === "circle"
}

function area(shape: Shape): number {
  switch (shape.kind) {
    case "circle": return Math.round(Math.PI * shape.radius ** 2)
    case "square": return shape.side ** 2
    default: {
      const unreachable: never = shape
      return unreachable
    }
  }
}

const shapes: Shape[] = [{ kind: "circle", radius: 2 }, { kind: "square", side: 3 }]
console.log(shapes.filter(isCircle).length, shapes.map(area).join(","))
