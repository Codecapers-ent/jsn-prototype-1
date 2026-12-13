// Uses symbols to give objects a hidden protocol that a library function looks for.
const serialize = Symbol("serialize")
const version = Symbol.for("app.version")

class Temperature {
  constructor(celsius) {
    this.celsius = celsius
  }
  [serialize]() {
    return `${this.celsius}C`
  }
  get [version]() {
    return 2
  }
}

const point = {
  x: 1,
  y: 2,
  [serialize]() {
    return `P(${this.x},${this.y})`
  },
}

function save(value) {
  if (value !== null && typeof value[serialize] === "function") {
    return `custom:${value[serialize]()} v${value[version] ?? 1}`
  }
  return `json:${JSON.stringify(value)}`
}

for (const value of [new Temperature(21), point, { plain: true }, [1, 2], null]) {
  console.log(save(value))
}

console.log("the symbol stays out of JSON and keys:", JSON.stringify(point), Object.keys(point).join(","))
console.log("but it is an own property:", Object.getOwnPropertySymbols(point).length, serialize in point)
console.log("registered symbols match across lookups:", Symbol.for("app.version") === version)
const symbols = [Symbol("b"), Symbol("a")]
console.log(symbols.map(symbol => symbol.description).sort().join(","))
