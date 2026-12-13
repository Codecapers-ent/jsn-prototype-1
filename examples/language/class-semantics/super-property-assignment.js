// Shows that `super.x = value` writes to `this`, not to the parent prototype, and that an arrow
// function inside a method sees the method's `super`.
class Parent {
  describe() {
    return `parent sees x = ${this.x}`
  }
}
Parent.prototype.x = "from parent prototype"

class Child extends Parent {
  setThroughSuper(value) {
    super.x = value
  }
  readThroughSuper() {
    return super.x
  }
  describe() {
    return `child, ${super.describe()}`
  }
  describeLater() {
    const later = () => super.describe()
    return later()
  }
  nestedArrows() {
    return (() => () => super.describe())()()
  }
}

const child = new Child()
console.log("own x before:", Object.hasOwn(child, "x"), child.x)
child.setThroughSuper(5)
console.log("own x after:", Object.hasOwn(child, "x"), child.x)
console.log("Parent.prototype.x:", Parent.prototype.x)
console.log("super.x reads the prototype:", child.readThroughSuper())
console.log("method:", child.describe())
console.log("arrow:", child.describeLater())
console.log("nested arrows:", child.nestedArrows())

// A setter on the parent prototype runs with `this` set to the instance.
class Base {
  set level(value) {
    this.recorded = `base setter got ${value}`
  }
}
class Derived extends Base {
  raise() {
    super.level = 7
    return this.recorded
  }
}
const derived = new Derived()
console.log("setter through super:", derived.raise())
console.log("own level:", Object.hasOwn(derived, "level"))

// Writing through super to a read-only inherited property throws in strict code.
class Frozen {}
Object.defineProperty(Frozen.prototype, "fixed", { value: 1, writable: false })
class Thawed extends Frozen {
  change() {
    super.fixed = 2
  }
}
try {
  new Thawed().change()
  console.log("no error")
} catch (error) {
  console.log("read-only write:", error.name)
}

// super in an object literal method refers to the object's prototype.
const proto = {
  greet() {
    return "hello from proto"
  },
}
const literal = {
  __proto__: proto,
  greet() {
    const viaArrow = () => super.greet()
    return `${viaArrow()}, then literal`
  },
  store(value) {
    super.stored = value
    return Object.hasOwn(this, "stored") && !Object.hasOwn(proto, "stored")
  },
}
console.log("object literal:", literal.greet())
console.log("object literal store is own:", literal.store(3), literal.stored)
