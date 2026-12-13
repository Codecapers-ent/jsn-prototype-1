// Reads the arguments object and the name and length properties of functions.
function countArguments() {
  return arguments.length
}
console.log(countArguments(), countArguments("a", "b", "c"))

function joinArguments(separator) {
  const rest = Array.prototype.slice.call(arguments, 1)
  return rest.join(separator)
}
console.log(joinArguments("-", 1, 2, 3))

function argumentsIsNotLinkedInStrictCode(value) {
  arguments[0] = "changed"
  return value
}
console.log(argumentsIsNotLinkedInStrictCode("original"))

function spreadArguments() {
  return [...arguments].reverse()
}
console.log(spreadArguments(1, 2, 3))

function noParameters() {}
function twoParameters(first, second) {}
function withDefault(first, second = 2, third) {}
function withRest(first, ...rest) {}
const anonymousArrow = () => {}
const namedExpression = function innerName() {}
const object = {
  method() {},
  get property() {
    return 1
  },
  ["computed" + "Key"]() {},
}

console.log(noParameters.name, noParameters.length)
console.log(twoParameters.name, twoParameters.length)
console.log(withDefault.name, withDefault.length)
console.log(withRest.name, withRest.length)
console.log(anonymousArrow.name, anonymousArrow.length)
console.log(namedExpression.name)
console.log(object.method.name, object.computedKey.name)
console.log(Object.getOwnPropertyDescriptor(object, "property").get.name)
console.log(twoParameters.bind(null).name, twoParameters.bind(null, 1).length)
console.log((function () {}).name === "", [function () {}][0].name === "")
