//
// Writes arrow functions in every form: no parameters, one parameter without parentheses, several
// parameters, expression and block bodies, an object literal returned in parentheses, default and
// rest parameters, destructured object and array parameters with defaults, and arrows that
// return arrows.
//

const noParameters = () => "no parameters"
const oneParameter = value => value * 2
const twoParameters = (left, right) => left - right
const blockBody = (values) => {
  let largest = -Infinity
  for (const value of values) {
    if (value > largest) {
      largest = value
    }
  }
  return largest
}
const blockWithoutReturn = () => {
  "only a statement"
}
const objectLiteral = (x, y) => ({ x, y, sum: x + y })
const blockNotObject = () => { label: 1 }
const defaults = (name = "guest", greeting = `hi ${name}`) => greeting
const rest = (first, ...others) => `${first} then ${others.length} more`
const objectPattern = ({ width, height = 10, unit: suffix = "px" }) => `${width * height}${suffix}`
const arrayPattern = ([first, , third = "none", ...tail]) => `${first} ${third} [${tail}]`
const nestedPattern = ({ position: { x, y } = { x: 0, y: 0 } } = {}) => `(${x}, ${y})`
const conditional = (value) => (value > 0 ? "positive" : value < 0 ? "negative" : "zero")
const comma = (value) => (value += 1, value * 10)
const returnsArrow = (factor) => (value) => value * factor
const trailingComma = (
  first,
  second,
) => first + second

console.log(noParameters())
console.log(oneParameter(21))
console.log(twoParameters(10, 4))
console.log(blockBody([3, 9, 2]))
console.log(blockWithoutReturn())
console.log(JSON.stringify(objectLiteral(2, 3)))
console.log("a brace after the arrow starts a block:", blockNotObject())
console.log(defaults(), defaults("ann"), defaults("ann", "hello"), defaults(undefined, "yo"))
console.log(rest("a"), "|", rest("a", "b", "c"))
console.log(objectPattern({ width: 3 }), objectPattern({ width: 2, height: 4, unit: "em" }))
console.log(arrayPattern([1, 2]), arrayPattern(["a", "b", "c", "d", "e"]))
console.log(nestedPattern(), nestedPattern({ position: { x: 5, y: 6 } }))
console.log(conditional(4), conditional(-4), conditional(0))
console.log(comma(4))
const triple = returnsArrow(3)
console.log(triple(5), returnsArrow(10)(5))
console.log(trailingComma(1, 2))
console.log("lengths:", [noParameters, oneParameter, twoParameters, defaults, rest, objectPattern]
  .map((arrow) => arrow.length).join(" "))
console.log("typeof:", typeof oneParameter)
console.log("prototype property:", Object.hasOwn(oneParameter, "prototype"))
try {
  new oneParameter(1)
} catch (error) {
  console.log("new on an arrow throws a", error.name)
}
