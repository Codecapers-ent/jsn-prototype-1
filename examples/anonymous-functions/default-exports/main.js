//
// Imports anonymous functions and classes that modules export as their default. An anonymous
// function, arrow, generator, async function or class exported with export default gets the
// name "default", whatever name the importing module gives it.
//

import greet from "./anonymous-function.js"
import double from "./anonymous-arrow.js"
import numbers from "./anonymous-generator.js"
import fetchLater from "./anonymous-async-function.js"
import Square from "./anonymous-class.js"
import named from "./named-function.js"
import * as namespace from "./anonymous-function.js"

//
// Prints the label and the name in quotes.
//
function show(label, value) {
  console.log(`${label}: ${JSON.stringify(value.name)}`)
}

show("function", greet)
show("arrow", double)
show("generator", numbers)
show("async function", fetchLater)
show("class", Square)
show("named function", named)
show("through the namespace", namespace.default)

console.log(greet("module"))
console.log(double(21))
console.log([...numbers()].join(" "))
console.log(new Square(3).area())
console.log(named())
console.log("the same function through both imports:", namespace.default === greet)
console.log(await fetchLater("data"))
