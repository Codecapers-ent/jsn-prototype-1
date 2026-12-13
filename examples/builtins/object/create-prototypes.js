//
// Object.create, Object.getPrototypeOf and Object.setPrototypeOf build and change prototype
// chains, and property lookup walks those chains.
//

const animal = {
  describe() {
    return this.name + " says " + this.sound
  },
}
const dog = Object.create(animal, { sound: { value: "woof", enumerable: true } })
dog.name = "Rex"
console.log(dog.describe())
console.log(Object.getPrototypeOf(dog) === animal)
console.log(animal.isPrototypeOf(dog), Object.prototype.isPrototypeOf(dog))
console.log(Object.hasOwn(dog, "describe"), "describe" in dog)

const bare = Object.create(null)
bare.key = "value"
console.log(Object.getPrototypeOf(bare))
console.log("toString" in bare, Object.keys(bare).join(","))

const cat = { name: "Tom", sound: "meow" }
console.log(Object.setPrototypeOf(cat, animal) === cat)
console.log(cat.describe())

console.log(Object.getPrototypeOf([]) === Array.prototype)
console.log(Object.getPrototypeOf(Array.prototype) === Object.prototype)
console.log(Object.getPrototypeOf(Object.prototype))
console.log(Object.getPrototypeOf(1) === Number.prototype)
console.log(Object.getPrototypeOf(function () {}) === Function.prototype)

try {
  Object.setPrototypeOf(animal, dog)
} catch (error) {
  console.log("cycle: " + error.constructor.name)
}
try {
  Object.setPrototypeOf(Object.preventExtensions({}), animal)
} catch (error) {
  console.log("closed: " + error.constructor.name)
}

const viaProto = { __proto__: animal, name: "Polly", sound: "hello" }
console.log(viaProto.describe(), Object.hasOwn(viaProto, "__proto__"))
