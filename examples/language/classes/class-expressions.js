// Creates classes from expressions, mixins and computed method names.
const Anonymous = class {
  hello() {
    return "hello from an anonymous class"
  }
}
const Named = class InnerName {
  whoAmI() {
    return InnerName.name
  }
}
console.log(new Anonymous().hello(), Anonymous.name)
console.log(new Named().whoAmI(), typeof InnerName)

const Serializable = Base => class extends Base {
  serialize() {
    return JSON.stringify(this)
  }
}
const Comparable = Base => class extends Base {
  compareTo(other) {
    return this.value - other.value
  }
}
class Item {
  constructor(value) {
    this.value = value
  }
}
class SmartItem extends Serializable(Comparable(Item)) {}
const small = new SmartItem(3)
const large = new SmartItem(10)
console.log(small.serialize(), small.compareTo(large), small instanceof Item)

const methodName = "dynamic"
class Computed {
  [methodName + "Method"]() {
    return "computed method"
  }
  static ["static" + "Method"]() {
    return "computed static"
  }
  get [`${methodName}Getter`]() {
    return "computed getter"
  }
  *[Symbol.iterator]() {
    yield 1
    yield 2
  }
}
const computed = new Computed()
console.log(computed.dynamicMethod(), Computed.staticMethod(), computed.dynamicGetter, [...computed])

function makeClass(greeting) {
  return class {
    greet(name) {
      return `${greeting}, ${name}`
    }
  }
}
const Formal = makeClass("Good evening")
const Casual = makeClass("Hey")
console.log(new Formal().greet("Ms. Kay"), "|", new Casual().greet("pal"))

let Shadowed = class Self {
  static make() {
    return new Self()
  }
}
const Original = Shadowed
Shadowed = null
console.log("the inner name still refers to the class:", Original.make() instanceof Original)

class Accessors {
  static #instances = 0
  static get instances() {
    return Accessors.#instances
  }
  constructor() {
    Accessors.#instances++
  }
}
new Accessors()
new Accessors()
console.log("static getter:", Accessors.instances)
