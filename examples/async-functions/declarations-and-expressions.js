//
// Defines async functions as declarations, anonymous and named expressions and arrow functions
// with and without braces, and prints what each call returns: a promise at once, and its value
// once the microtasks have run.
//

//
// Returns the sum of two numbers from an async function declaration.
//
async function addDeclared(left, right) {
  return left + right
}

const addAnonymous = async function (left, right) {
  return left + right
}

const addNamed = async function sum(left, right) {
  return left + right
}

const addArrow = async (left, right) => left + right

const addArrowWithBraces = async (left, right) => {
  const total = left + right
  return total
}

const addOneArrow = async value => value + 1

const forms = [
  ["declaration", addDeclared],
  ["anonymous expression", addAnonymous],
  ["named expression", addNamed],
  ["arrow without braces", addArrow],
  ["arrow with braces", addArrowWithBraces],
]

for (const [label, add] of forms) {
  const result = add(2, 3)
  console.log(`${label}: returns a Promise right away: ${result instanceof Promise}`)
  result.then((value) => {
    console.log(`${label}: the promise fulfils with ${value}`)
  })
}

addOneArrow(41).then((value) => {
  console.log(`one parameter without parentheses: ${value}`)
})

console.log("names:", forms.map(([, add]) => add.name).join(", "), addOneArrow.name)
console.log("lengths:", forms.map(([, add]) => add.length).join(", "), addOneArrow.length)
console.log("typeof:", typeof addDeclared)
console.log("constructor:", addDeclared.constructor.name)
console.log("tag:", Object.prototype.toString.call(addArrow))
console.log("declaration has a prototype property:", Object.hasOwn(addDeclared, "prototype"))
console.log("arrow has a prototype property:", Object.hasOwn(addArrow, "prototype"))

try {
  new addDeclared(1, 2)
} catch (error) {
  console.log("new on an async function throws a", error.name)
}

console.log("the synchronous code ends before any promise fulfils")
