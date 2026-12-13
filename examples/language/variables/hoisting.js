// Shows that var and function declarations are hoisted while let, const and class wait.
console.log("var before its line:", early)
var early = "assigned"
console.log("var after its line:", early)

console.log("function before its line:", square(6))
function square(value) {
  return value * value
}

function readTooSoon(label, read) {
  try {
    read()
    console.log(label, "was readable")
  } catch (error) {
    console.log(label, "throws", error.name, error instanceof ReferenceError)
  }
}

readTooSoon("let", () => lateLet)
readTooSoon("const", () => lateConst)
readTooSoon("class", () => new LateClass())
let lateLet = 1
const lateConst = 2
class LateClass {}
readTooSoon("let after its line", () => lateLet)

function shadowing() {
  console.log("inner var is hoisted as undefined:", typeof message, message)
  var message = "inner"
  return message
}
var message = "outer"
console.log(shadowing(), message)

{
  try {
    console.log("typeof in the dead zone:", typeof notYet)
  } catch (error) {
    console.log("typeof in the dead zone throws", error.name)
  }
  let notYet = 0
}

console.log("nested function declarations are hoisted too:", outer())
function outer() {
  return inner()
  function inner() {
    return "inner result"
  }
}
