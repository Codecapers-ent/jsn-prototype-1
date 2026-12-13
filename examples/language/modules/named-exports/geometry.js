// Exports constants, functions and a class by name, some under other names.
export const PI_APPROXIMATION = 3.14159
export let unitName = "cm"

export function circleArea(radius) {
  return PI_APPROXIMATION * radius * radius
}

export class Rectangle {
  constructor(width, height) {
    this.width = width
    this.height = height
  }
  area() {
    return this.width * this.height
  }
}

function perimeterOfSquare(side) {
  return 4 * side
}
const internalScale = 10

export { perimeterOfSquare as squarePerimeter, internalScale as scale }
export { internalScale as "scale factor" }
export const [firstPrime, secondPrime] = [2, 3], { label } = { label: "shapes" }
