// Shows how this depends on how a function is called, not where it is defined.
const counter = {
  count: 0,
  increment() {
    this.count++
    return this.count
  },
}
counter.increment()
console.log("method call:", counter.increment())

const detached = counter.increment
try {
  detached()
} catch (error) {
  console.log("a detached method has this undefined in a module:", error.name)
}

function whatIsThis() {
  return this === undefined ? "undefined" : this.label
}
const first = { label: "first", whatIsThis }
const second = { label: "second", whatIsThis }
console.log(first.whatIsThis(), second.whatIsThis(), whatIsThis())
console.log("bracket access is a method call too:", first["whatIsThis"]())
console.log("parentheses keep the method call:", (first.whatIsThis)())
console.log("a comma expression loses it:", (0, first.whatIsThis)())

const nested = {
  label: "outer",
  inner: { label: "inner", whatIsThis },
}
console.log(nested.inner.whatIsThis())

const button = {
  label: "Save",
  handlers: [],
  onClick(handler) {
    this.handlers.push(handler)
  },
  click() {
    return this.handlers.map(handler => handler())
  },
}
button.onClick(function () {
  return this === undefined ? "plain function: this is undefined" : "set"
})
button.onClick(() => "arrow: this is the module's undefined: " + (this === undefined))
console.log(button.click())

const chain = {
  value: 1,
  double() {
    this.value *= 2
    return this
  },
  add(amount) {
    this.value += amount
    return this
  },
}
console.log("chained methods:", chain.double().add(3).double().value)
