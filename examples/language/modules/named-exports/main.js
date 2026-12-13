// Imports named exports, renames some on import and reads a string-named export.
import { circleArea, Rectangle, PI_APPROXIMATION, unitName } from "./geometry.js"
import { squarePerimeter as perimeter, scale } from "./geometry.js"
import { "scale factor" as scaleFactor, firstPrime, secondPrime, label } from "./geometry.js"

console.log(PI_APPROXIMATION, unitName)
console.log(circleArea(2).toFixed(3))
console.log(new Rectangle(3, 5).area())
console.log(perimeter(4), scale, scaleFactor)
console.log(firstPrime, secondPrime, label)

try {
  unitName = "inch"
} catch (error) {
  console.log("an imported binding is read-only:", error.name)
}
