// Uses in, delete, instanceof and the increment operators on properties.
const car = { make: "Volvo", year: 2019 }
console.log("make" in car, "model" in car, "toString" in car)
console.log(0 in ["a"], 1 in ["a"], "length" in [])

console.log(delete car.year, car.year, "year" in car)
console.log(delete car.notThere)

const frozen = Object.freeze({ fixed: 1 })
try {
  delete frozen.fixed
} catch (error) {
  console.log("deleting a frozen property throws", error.name)
}

class Shape {}
class Circle extends Shape {}
const circle = new Circle()
console.log(circle instanceof Circle, circle instanceof Shape, circle instanceof Object, circle instanceof Array)
console.log([] instanceof Array, [] instanceof Object, Object.create(null) instanceof Object)

class Even {
  static [Symbol.hasInstance](value) {
    return value % 2 === 0
  }
}
console.log("custom instanceof:", 4 instanceof Even, 3 instanceof Even)

const stats = { visits: 0 }
stats.visits++
stats["visits"] += 2
++stats.visits
console.log(stats.visits)
const array = [10]
console.log(array[0]--, array[0], --array[0])

let text = "5"
text++
console.log("increment converts:", text, typeof text)

try {
  "key" in "a string"
} catch (error) {
  console.log("in on a primitive throws", error.name)
}
