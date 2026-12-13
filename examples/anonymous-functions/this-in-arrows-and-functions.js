//
// Compares this in arrow functions and in function expressions. A function expression gets its
// this from the call: the object before the dot, the value given to call, apply or bind, or
// undefined for a plain call in a module. An arrow takes this from the code around it, and call,
// apply and bind cannot change it.
//

//
// Prints the label and what this is: the label of the object, or undefined.
//
function describeThis(label, value) {
  console.log(`${label}: ${value === undefined ? "undefined" : value.label}`)
}

const timer = {
  label: "timer",
  ticks: [1, 2],
  //
  // Reads this from a function expression callback and from an arrow callback.
  //
  callbacks() {
    this.ticks.forEach(function () {
      describeThis("function expression callback", this)
    })
    this.ticks.forEach(() => {
      describeThis("arrow callback", this)
    })
    this.ticks.forEach(function () {
      describeThis("function expression with a thisArg", this)
    }, { label: "thisArg" })
  },
  arrowProperty: () => this,
  functionProperty: function () {
    return this
  },
  //
  // Returns an arrow made in this method, which keeps the this of the method.
  //
  makeArrow() {
    return () => this
  },
  //
  // Returns a function expression made in this method, which gets its own this.
  //
  makeFunction() {
    return function () {
      return this
    }
  },
}

timer.callbacks()
describeThis("arrow as a property", timer.arrowProperty())
describeThis("function expression as a property", timer.functionProperty())

const arrow = timer.makeArrow()
const other = { label: "other" }
describeThis("arrow called alone", arrow())
describeThis("arrow with call", arrow.call(other))
describeThis("arrow with apply", arrow.apply(other, []))
describeThis("arrow after bind", arrow.bind(other)())
other.borrowed = arrow
describeThis("arrow as a method of another object", other.borrowed())

const plain = timer.makeFunction()
describeThis("function expression called alone", plain())
describeThis("function expression with call", plain.call(other))
other.borrowedFunction = plain
describeThis("function expression as a method of another object", other.borrowedFunction())
describeThis("function expression after bind", plain.bind(timer)())

//
// Has an arrow in a class field, which keeps the instance as this, and a method, which gets this
// from the call.
//
class Clicker {
  label = "clicker"
  count = 0
  onClickArrow = () => {
    this.count += 1
    return this
  }

  //
  // Returns this, which depends on how the method is called.
  //
  onClickMethod() {
    return this
  }
}
const clicker = new Clicker()
const { onClickArrow, onClickMethod } = clicker
describeThis("class field arrow taken off the instance", onClickArrow())
describeThis("method taken off the instance", onClickMethod())

const nested = {
  label: "outer",
  //
  // Nests arrows inside arrows inside a method, and a function expression in between.
  //
  run() {
    const first = () => () => () => this
    describeThis("arrow three levels deep", first()()())
    const broken = function () {
      return () => this
    }
    describeThis("arrow inside a function expression", broken()())
    describeThis("same with call", broken.call({ label: "given to call" })())
  },
}
nested.run()

describeThis("top-level arrow in a module", (() => this)())
