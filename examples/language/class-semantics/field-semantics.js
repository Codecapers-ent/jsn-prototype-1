// Shows that class fields are defined on the instance, not assigned: a parent setter with the same
// name does not run, fields appear as own properties in declaration order, and a subclass's field
// initializers run right after super() returns.
const log = []

class Parent {
  set value(v) {
    log.push(`parent setter got ${v}`)
  }
  get value() {
    return "parent getter"
  }
}

class Child extends Parent {
  value = "child field"
}

const child = new Child()
console.log("setter log:", JSON.stringify(log))
console.log("child.value:", child.value)
const descriptor = Object.getOwnPropertyDescriptor(child, "value")
console.log("descriptor:", descriptor.value, descriptor.writable, descriptor.enumerable, descriptor.configurable)

// Assignment in the constructor, unlike a field, does run the inherited setter.
class Assigning extends Parent {
  constructor() {
    super()
    this.value = "assigned"
  }
}
new Assigning()
console.log("setter log after assignment:", JSON.stringify(log))

// Fields are own properties in declaration order, with computed keys and symbols.
const symbolKey = Symbol("tag")
let counter = 0
// The semicolons stop the computed keys from being read as indexes into the previous initializer.
class Ordered {
  zeta = 1;
  alpha = 2;
  ["computed" + ++counter] = 3;
  [symbolKey] = 4;
  middle;
  2 = "numeric";
  1 = "first numeric";
}
const ordered = new Ordered()
console.log("own names:", Object.getOwnPropertyNames(ordered).join(" "))
console.log("own symbols:", Object.getOwnPropertySymbols(ordered).length, ordered[symbolKey])
console.log("middle:", Object.hasOwn(ordered, "middle"), ordered.middle)
new Ordered()
console.log("computed keys evaluated once:", counter)

// A field defined on a frozen object that the base constructor returned throws instead of being skipped.
class ReturnsFrozen {
  constructor() {
    return Object.freeze({})
  }
}
class AddsField extends ReturnsFrozen {
  extra = 1
}
try {
  new AddsField()
  console.log("no error")
} catch (error) {
  console.log("field on frozen object:", error.name)
}

// Initializers run in order: base fields, base constructor body, then subclass fields right after
// super() returns, then the rest of the subclass constructor.
const order = []
function note(text, result) {
  order.push(text)
  return result
}

class Base {
  baseField = note("base field", 1)
  constructor() {
    note("base constructor body")
  }
}

class Derived extends Base {
  first = note("derived first field", this.baseField + 1)
  second = note("derived second field", this.first + 1)
  constructor() {
    note("derived constructor before super")
    super()
    note(`derived constructor after super, second = ${this.second}`)
  }
}

new Derived()
for (const step of order) {
  console.log("step:", step)
}

// `this` in an initializer is the new instance, and an arrow field captures it.
class Counter {
  count = 0
  increment = () => ++this.count
}
const counterInstance = new Counter()
const { increment } = counterInstance
increment()
increment()
console.log("arrow field count:", counterInstance.count)
console.log("arrow field is own:", Object.hasOwn(counterInstance, "increment"), Object.hasOwn(Counter.prototype, "increment"))
