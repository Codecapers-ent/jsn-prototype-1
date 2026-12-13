// Writes functions that act differently by the type of their arguments, as a JavaScript API often does.
function repeat(value, times = 2) {
  if (typeof value === "string") {
    return value.repeat(times)
  }
  if (typeof value === "number") {
    return value * times
  }
  if (typeof value === "function") {
    const results = []
    for (let index = 0; index < times; index++) {
      results.push(value(index))
    }
    return results
  }
  if (Array.isArray(value)) {
    return Array.from({ length: times }, () => value).flat()
  }
  throw new TypeError(`cannot repeat a value of type ${value === null ? "null" : typeof value}`)
}
console.log(repeat("ab", 3), repeat(7), repeat(index => index * index, 4), repeat([1, 2]))
for (const bad of [null, undefined, true, { a: 1 }]) {
  try {
    repeat(bad)
  } catch (error) {
    console.log(error.message)
  }
}

function defined(value) {
  return typeof value !== "undefined"
}
let declaredButEmpty
console.log(defined(declaredButEmpty), defined(0), typeof undeclaredGlobal !== "undefined")

function toList(input) {
  switch (typeof input) {
    case "undefined":
      return []
    case "object":
      return input === null ? [] : Array.isArray(input) ? input : Object.values(input)
    default:
      return [input]
  }
}
console.log(toList(), toList(null), toList([1, 2]), toList({ a: "x", b: "y" }), toList("solo"))
