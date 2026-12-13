//
// Recurses through the name of a named function expression. The name is a binding inside the
// function only, so the recursion keeps working when the variable that held the function changes,
// the name cannot be seen outside, and assigning to it inside throws in strict mode.
//

let factorial = function fact(value) {
  return value <= 1 ? 1 : value * fact(value - 1)
}
const saved = factorial
factorial = () => "replaced"
console.log("recursion through the inner name survives a change of the variable:", saved(10))
console.log("the variable now holds:", factorial())
console.log("the inner name outside the function:", typeof fact)

let badFactorial = function (value) {
  return value <= 1 ? 1 : value * badFactorial(value - 1)
}
const badSaved = badFactorial
badFactorial = () => 0
console.log("recursion through the variable breaks after the change:", badSaved(5))

const walk = function visit(node, depth = 0) {
  const line = `${"  ".repeat(depth)}${node.name}`
  return [line, ...(node.children ?? []).flatMap((child) => visit(child, depth + 1))]
}
const tree = {
  name: "root",
  children: [{ name: "left", children: [{ name: "leaf" }] }, { name: "right" }],
}
console.log(walk(tree).join("\n"))

const readOnly = function locked() {
  try {
    locked = null
  } catch (error) {
    return `assigning to the inner name throws a ${error.name}`
  }
  return "assigned"
}
console.log(readOnly())

const shadowed = function value() {
  const value = "a local shadows the name"
  return value
}
console.log(shadowed())

const parameterWins = function input(input) {
  return `the parameter wins: ${input}`
}
console.log(parameterWins("argument"))

const countdown = function tick(count, seen = []) {
  seen.push(count)
  return count === 0 ? seen : tick(count - 1, seen)
}
console.log("countdown:", countdown(5).join(" "))

const callbacks = [3, 4, 5].map(function fibonacci(index) {
  return index < 2 ? index : fibonacci(index - 1) + fibonacci(index - 2)
})
console.log("a named callback recurses through its name:", callbacks.join(" "))

const evenOdd = {
  isEven: function even(value) {
    return value === 0 ? true : evenOdd.isOdd(value - 1)
  },
  isOdd: function odd(value) {
    return value === 0 ? false : evenOdd.isEven(value - 1)
  },
}
console.log("mutual recursion:", evenOdd.isEven(10), evenOdd.isOdd(7), evenOdd.isEven.name)
