// Defines functions as declarations, expressions, named expressions and immediately invoked ones.
function declared() {
  return "declared"
}
const expression = function () {
  return "expression"
}
const named = function factorial(value) {
  return value <= 1 ? 1 : value * factorial(value - 1)
}
console.log(declared(), expression(), named(5))
console.log("the inner name is only visible inside:", typeof factorial)

const result = (function (base) {
  const hidden = base * 2
  return hidden + 1
})(20)
console.log("immediately invoked:", result)

const counter = (() => {
  let count = 0
  return () => ++count
})()
counter()
console.log("module pattern:", counter())

function returnsNothing() {}
function returnsEarly(flag) {
  if (flag) {
    return "early"
  }
  return
}
console.log(returnsNothing(), returnsEarly(true), returnsEarly(false))

function outer() {
  function helper(value) {
    return value.toUpperCase()
  }
  return helper("nested")
}
console.log(outer())

const functionsAreObjects = function tagged() {}
functionsAreObjects.description = "a property on a function"
console.log(functionsAreObjects.description, typeof functionsAreObjects, functionsAreObjects instanceof Function)

function sameNameParameter(value) {
  {
    const value = "shadowed"
    return value
  }
}
console.log(sameNameParameter("original"))
