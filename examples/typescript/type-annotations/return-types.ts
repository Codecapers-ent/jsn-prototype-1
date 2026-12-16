// Annotates what functions and methods return: declarations, expressions, generators, class
// methods, static methods, getters and object literal methods. The types are erased, so each one
// runs as the same JavaScript would.
function square(value: number): number {
  return value * value
}

const shout = function (text: string): string {
  return text.toUpperCase()
}

function* count(limit: number): any {
  for (let index = 0; index < limit; index++) {
    yield index
  }
}

async function later(value: number) {
  return value + 1
}

class Celsius {
  static freezing(): number {
    return 0
  }

  toFahrenheit(degrees: number): number {
    return (degrees * 9) / 5 + 32
  }

  get unit(): string {
    return "C"
  }

  set label(text: string) {
    console.log(`label set to ${text}`)
  }
}

const counter = {
  total: 0,
  add(amount: number): number {
    this.total += amount
    return this.total
  },
}

console.log(square(7), shout("quiet"))
console.log([...count(4)].join(","))
const thermometer = new Celsius()
console.log(thermometer.toFahrenheit(100), thermometer.toFahrenheit(Celsius.freezing()))
console.log(thermometer.unit)
thermometer.label = "kitchen"
counter.add(2)
console.log(counter.add(3))
later(41).then(function (value: number): any {
  console.log("later", value)
})
