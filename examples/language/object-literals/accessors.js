// Uses getters and setters in an object literal to compute and validate properties.
const rectangle = {
  width: 4,
  height: 3,
  get area() {
    return this.width * this.height
  },
  get dimensions() {
    return `${this.width}x${this.height}`
  },
  set dimensions(text) {
    const [width, height] = text.split("x").map(Number)
    this.width = width
    this.height = height
  },
}
console.log(rectangle.area, rectangle.dimensions)
rectangle.dimensions = "10x2"
console.log(rectangle.area, rectangle.width, rectangle.height)
try {
  rectangle.area = 1000
} catch (error) {
  console.log("assigning to a property with only a getter throws", error.name, "and area stays", rectangle.area)
}

const temperature = {
  _celsius: 0,
  get fahrenheit() {
    return this._celsius * 9 / 5 + 32
  },
  set fahrenheit(value) {
    this._celsius = (value - 32) * 5 / 9
  },
  get celsius() {
    return this._celsius
  },
  set celsius(value) {
    if (typeof value !== "number") {
      throw new TypeError("celsius must be a number")
    }
    this._celsius = value
  },
}
temperature.celsius = 100
console.log(temperature.fahrenheit)
temperature.fahrenheit = 32
console.log(temperature.celsius)
try {
  temperature.celsius = "hot"
} catch (error) {
  console.log(error.name + ": " + error.message)
}

const descriptor = Object.getOwnPropertyDescriptor(rectangle, "area")
console.log(typeof descriptor.get, descriptor.set, descriptor.enumerable, descriptor.configurable)

const log = []
const watched = {
  _value: 1,
  get value() {
    log.push("read")
    return this._value
  },
  set value(next) {
    log.push(`write ${next}`)
    this._value = next
  },
}
watched.value += 5
watched.value++
console.log(watched.value, log.join(", "))
