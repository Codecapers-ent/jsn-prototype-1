//
// Every Reflect function: they perform the basic object operations as functions and return
// booleans where the operators would throw.
//

const target = { a: 1 }
console.log(
  Reflect.get(target, "a"),
  Reflect.set(target, "b", 2),
  target.b,
  Reflect.has(target, "b"),
)
console.log(
  Reflect.deleteProperty(target, "b"),
  Reflect.has(target, "b"),
  Reflect.ownKeys({ b: 1, [Symbol("s")]: 2, 0: 3 })
    .map(String)
    .join(","),
)
console.log(
  Reflect.defineProperty(target, "c", { value: 3 }),
  JSON.stringify(Reflect.getOwnPropertyDescriptor(target, "c")),
)
console.log(
  Reflect.defineProperty(Object.freeze({}), "x", { value: 1 }),
  Reflect.set(Object.freeze({ y: 1 }), "y", 2),
)
console.log(
  Reflect.getPrototypeOf(target) === Object.prototype,
  Reflect.setPrototypeOf(target, null),
  Reflect.getPrototypeOf(target),
)
console.log(
  Reflect.isExtensible(target),
  Reflect.preventExtensions(target),
  Reflect.isExtensible(target),
  Reflect.setPrototypeOf(target, {}),
)
console.log(
  Reflect.apply(Math.max, undefined, [1, 3, 2]),
  Reflect.apply(String.prototype.slice, "hello", [1, 3]),
)

class Shape {
  constructor(sides) {
    this.sides = sides
    this.kind = new.target.name
  }
}
class Square extends Shape {}
const built = Reflect.construct(Shape, [4], Square)
console.log(built.sides, built.kind, built instanceof Square)

const withGetter = {
  get value() {
    return this.base * 2
  },
  set value(next) {
    this.base = next / 2
  },
}
const receiver = { base: 21 }
console.log(Reflect.get(withGetter, "value", receiver))
Reflect.set(withGetter, "value", 100, receiver)
console.log(receiver.base, withGetter.base)

for (const action of [
  () => Reflect.get(1, "x"),
  () => Reflect.apply(1),
  () => Reflect.construct(() => {}, []),
]) {
  try {
    action()
  } catch (error) {
    console.log(error.constructor.name)
  }
}
console.log(Object.prototype.toString.call(Reflect), typeof Reflect, Reflect[Symbol.toStringTag])
