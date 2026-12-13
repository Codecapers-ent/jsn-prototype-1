//
// Function constructors and classes: new.target names the constructor new was called with,
// instanceof walks the prototype chain, and calling a class without new throws.
//

function Legacy(value) {
  if (!new.target) {
    return new Legacy(value)
  }
  this.value = value
}
console.log(new Legacy(1).value, Legacy(2).value, Legacy(3) instanceof Legacy)

class Base {
  constructor() {
    this.made = new.target.name
  }
}
class Derived extends Base {}
console.log(new Base().made, new Derived().made)

try {
  Base()
} catch (error) {
  console.log(error.constructor.name)
}

function ReturnsObject() {
  this.ignored = true
  return { replaced: true }
}
function ReturnsPrimitive() {
  this.kept = true
  return 5
}
console.log(JSON.stringify(new ReturnsObject()), JSON.stringify(new ReturnsPrimitive()))

const arrow = () => {}
try {
  new arrow()
} catch (error) {
  console.log("arrow: " + error.constructor.name)
}
try {
  new { method() {} }.method()
} catch (error) {
  console.log("method: " + error.constructor.name)
}

const instance = Reflect.construct(Base, [], Derived)
console.log(instance.made, instance instanceof Derived)
console.log(Function.prototype[Symbol.hasInstance].call(Base, new Derived()))
