// Sets an object's prototype with __proto__ in a literal and calls super methods from it.
const animal = {
  kind: "animal",
  describe() {
    return `a ${this.kind} named ${this.name}`
  },
  speak() {
    return "..."
  },
}
const dog = {
  __proto__: animal,
  kind: "dog",
  name: "Rex",
  speak() {
    return "Woof, and the animal says " + super.speak()
  },
}
console.log(dog.describe())
console.log(dog.speak())
console.log(Object.getPrototypeOf(dog) === animal)
console.log("own keys:", Object.keys(dog))

const noPrototype = { __proto__: null, only: "own" }
console.log("no prototype:", Object.getPrototypeOf(noPrototype), "toString" in noPrototype)

const computedProtoKey = { ["__proto__"]: "just a property" }
console.log("computed __proto__ is an ordinary key:", Object.getPrototypeOf(computedProtoKey) === Object.prototype, computedProtoKey.__proto__)

const base = { greet() { return "hello from base" } }
const derived = {
  __proto__: base,
  greet() {
    return super.greet().toUpperCase()
  },
}
const borrowed = { greet: derived.greet }
console.log(derived.greet(), "|", borrowed.greet())
