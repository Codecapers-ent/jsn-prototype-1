// Builds prototype chains with Object.create and follows method lookup through them.
const vehicle = {
  wheels: 4,
  describe() {
    return `${this.name} has ${this.wheels} wheels`
  },
}
const bike = Object.create(vehicle)
bike.name = "bike"
bike.wheels = 2
const car = Object.create(vehicle, { name: { value: "car", enumerable: true, writable: true } })

console.log(bike.describe())
console.log(car.describe())
console.log(Object.getPrototypeOf(bike) === vehicle, vehicle.isPrototypeOf(car))
console.log("own:", Object.hasOwn(car, "wheels"), "inherited:", "wheels" in car)

vehicle.honk = function () {
  return `${this.name} honks`
}
console.log("a method added later is found:", car.honk())

const sportsCar = Object.create(car)
sportsCar.name = "sports car"
console.log(sportsCar.describe(), "|", sportsCar.honk())

let chain = []
for (let current = sportsCar; current !== null; current = Object.getPrototypeOf(current)) {
  chain.push(current === Object.prototype ? "Object.prototype" : current.name ?? "vehicle")
}
console.log("chain:", chain.join(" -> "))

const dictionary = Object.create(null)
dictionary.toString = "just a key"
console.log("a dictionary with no prototype:", dictionary.toString, Object.getPrototypeOf(dictionary))

delete bike.wheels
console.log("after deleting the own property the inherited one shows:", bike.wheels)

const shadow = Object.create({ get value() { return "from prototype getter" } })
try {
  shadow.value = "own"
} catch (error) {
  console.log("an inherited getter without a setter blocks assignment:", error.name)
}
Object.defineProperty(shadow, "value", { value: "own value" })
console.log(shadow.value)
