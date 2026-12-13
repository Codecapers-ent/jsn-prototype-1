// Imports a whole module as a namespace object and inspects it.
import * as colors from "./colors.js"

console.log(colors.red, colors.blue)
console.log(colors.mix(colors.red, colors.green))
console.log("the default export:", colors.default)
console.log("keys in order:", Object.keys(colors).join(","))
console.log("tag:", colors[Symbol.toStringTag], Object.prototype.toString.call(colors))
console.log("no prototype:", Object.getPrototypeOf(colors))
console.log("has:", "mix" in colors, "purple" in colors)
const name = "green"
console.log("computed access:", colors[name])
try {
  colors.red = "changed"
} catch (error) {
  console.log("writing to a namespace throws", error.name)
}
try {
  colors.purple = "new"
} catch (error) {
  console.log("adding to a namespace throws", error.name)
}
const { red, ...others } = colors
console.log("destructured:", red, Object.keys(others).join(","))
