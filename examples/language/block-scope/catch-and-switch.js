// Shows the scopes of catch parameters, switch bodies and names shadowed in nested blocks.
const error = "outer error variable"
try {
  throw new Error("inner")
} catch (error) {
  console.log("the catch parameter shadows:", error.message)
}
console.log("outside the catch:", error)

try {
  throw new Error("scoped")
} catch ({ message }) {
  const detail = `caught ${message}`
  console.log(detail)
}
console.log("detail outside the catch:", typeof detail)

function classify(value) {
  switch (typeof value) {
    case "number": {
      const label = value > 0 ? "positive" : "not positive"
      return label
    }
    case "string": {
      const label = value.length > 3 ? "long text" : "short text"
      return label
    }
    default: {
      const label = "other"
      return label
    }
  }
}
console.log(classify(5), classify(-1), classify("hi"), classify("hello"), classify(null))

let total = 0
for (const value of [1, 2, 3]) {
  let total = value * 100
  total += 1
}
console.log("the outer total is untouched:", total)

const results = []
for (let outer = 0; outer < 2; outer++) {
  for (let outer = 10; outer < 12; outer++) {
    results.push(outer)
  }
  results.push(`after inner ${outer}`)
}
console.log(results.join(" "))

let counter = 0
{
  counter++
  let counter2 = counter * 10
  {
    counter2++
    counter += counter2
  }
}
console.log("blocks can change outer variables:", counter)
