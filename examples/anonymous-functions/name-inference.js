//
// Prints the name property of anonymous functions, which the language fills in from where the
// function is defined: the variable, the property key, a symbol key in brackets, a default value,
// an assignment. A function with no place to take a name from, such as one in parentheses on its
// own, in an array or returned from a function, has the empty string as its name.
//

//
// Prints the label and the name in quotes, so an empty name shows.
//
function show(label, fn) {
  console.log(`${label}: ${JSON.stringify(fn.name)}`)
}

const constFunction = function () {}
let letArrow = () => {}
var varFunction = function () {}
show("const with a function expression", constFunction)
show("let with an arrow", letArrow)
show("var with a function expression", varFunction)

const keepsOwnName = function own() {}
show("a named function expression keeps its own name", keepsOwnName)

let assignedLater
assignedLater = () => {}
show("assigned after the declaration", assignedLater)

let filled
filled ??= () => {}
show("logical assignment", filled)

const generator = function* () {}
const asyncFunction = async function () {}
const asyncArrow = async () => {}
const asyncGenerator = async function* () {}
show("generator expression", generator)
show("async function expression", asyncFunction)
show("async arrow", asyncArrow)
show("async generator expression", asyncGenerator)

const AnonymousClass = class {}
show("class expression", AnonymousClass)

const object = {
  property: function () {},
  arrow: () => {},
  method() {},
  "quoted key": () => {},
  42: () => {},
  [Symbol("described")]: () => {},
  [Symbol()]: () => {},
  get size() {
    return 1
  },
  set size(value) {},
}
show("property with a function expression", object.property)
show("property with an arrow", object.arrow)
show("method", object.method)
show("quoted key", object["quoted key"])
show("number key", object[42])
for (const symbol of Object.getOwnPropertySymbols(object)) {
  show(`symbol key ${String(symbol)}`, object[symbol])
}
const sizeDescriptor = Object.getOwnPropertyDescriptor(object, "size")
show("getter", sizeDescriptor.get)
show("setter", sizeDescriptor.set)

//
// Returns the default function, so its name can be read.
//
function withDefault(callback = () => {}) {
  return callback
}
show("default parameter", withDefault())

const { destructured = function () {} } = {}
show("destructuring default", destructured)
const [fromArray = () => {}] = []
show("array destructuring default", fromArray)

class Fields {
  field = () => {}
  static staticField = function () {}
  #hidden = () => {}

  //
  // Returns the private field, so its name can be read.
  //
  hidden() {
    return this.#hidden
  }
}
show("class field", new Fields().field)
show("static class field", Fields.staticField)
show("private class field", new Fields().hidden())

show("a function expression in parentheses", function () {})
show("an arrow in parentheses", () => {})
console.log("(function () {}).name:", JSON.stringify((function () {}).name))
show("in an array", [function () {}][0])
show("returned from a function", (() => () => {})())
const notAssigned = { key: (0, function () {}) }
show("after a comma operator", notAssigned.key)
const ternary = true ? () => {} : null
show("from a conditional", ternary)

show("bound", constFunction.bind(null))
show("bound twice", constFunction.bind(null).bind(null))
show("bound anonymous", (() => {}).bind(null))

const renamed = () => {}
Object.defineProperty(renamed, "name", { value: "renamed" })
show("renamed with defineProperty", renamed)
const nameDescriptor = Object.getOwnPropertyDescriptor(constFunction, "name")
console.log("name is writable:", nameDescriptor.writable,
  "configurable:", nameDescriptor.configurable)
