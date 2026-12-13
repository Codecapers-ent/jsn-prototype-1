//
// Functions carry name, length and prototype properties, which follow fixed rules for each kind of
// function. length counts the parameters before the first one with a default or a rest.
//

function plain(a, b) {}
const arrow = (a) => a
const anonymous = [function () {}][0]
const assigned = function () {}
const method = {
  shorthand() {},
  get size() {
    return 1
  },
  ["computed" + 1]() {},
}
class Shape {
  static create() {}
  area() {}
}

console.log(plain.name, plain.length)
console.log(arrow.name, arrow.length)
console.log(JSON.stringify(anonymous.name), assigned.name)
console.log(method.shorthand.name, method.computed1.name)
console.log(Object.getOwnPropertyDescriptor(method, "size").get.name)
console.log(Shape.name, Shape.create.name, Shape.prototype.area.name, Shape.length)
console.log(((a, b = 1, c) => {}).length, ((...rest) => {}).length, (({ a }, [b]) => {}).length)

const keyed = Symbol("keyed")
const holder = { [keyed]() {} }
console.log(holder[keyed].name)

console.log(typeof plain.prototype, plain.prototype.constructor === plain)
console.log(arrow.prototype, method.shorthand.prototype)
console.log(typeof function* () {}.prototype)

const descriptor = Object.getOwnPropertyDescriptor(plain, "name")
console.log(descriptor.writable, descriptor.enumerable, descriptor.configurable)
Object.defineProperty(plain, "name", { value: "renamed" })
console.log(plain.name)

console.log(
  typeof Function.prototype,
  Function.prototype.length,
  JSON.stringify(Function.prototype.name),
)
console.log(Object.getPrototypeOf(async () => {}) === Function.prototype)
