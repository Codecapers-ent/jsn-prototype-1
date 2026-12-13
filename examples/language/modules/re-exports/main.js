// Imports everything through one index module that re-exports from three others.
import describeCircles, { circleArea, circleFact, squareArea, SIDES, triangle, area } from "./shapes/index.js"
import * as shapes from "./shapes/index.js"

console.log(circleArea(1), squareArea(3), SIDES)
console.log(triangle.triangleArea(4, 5), triangle.SIDES, area(6, 2))
console.log(circleFact, "|", describeCircles)
console.log(Object.keys(shapes).join(","))
console.log("the nested namespace is the triangle module:", shapes.triangle.triangleArea === area)
