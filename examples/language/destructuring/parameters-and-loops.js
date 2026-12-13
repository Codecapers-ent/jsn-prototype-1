// Destructures in function parameters, for-of loops, catch clauses and returned values.
function formatUser({ name, age = "unknown", tags: [firstTag = "none"] = [] }) {
  return `${name} (${age}) ${firstTag}`
}
console.log(formatUser({ name: "Lin", age: 31, tags: ["admin"] }))
console.log(formatUser({ name: "Sam" }))

function drawLine({ from: { x: startX, y: startY }, to: { x: endX, y: endY } } = { from: { x: 0, y: 0 }, to: { x: 1, y: 1 } }) {
  return `(${startX},${startY}) -> (${endX},${endY})`
}
console.log(drawLine({ from: { x: 2, y: 3 }, to: { x: 5, y: 8 } }))
console.log(drawLine())

const distance = ([x1, y1], [x2, y2]) => Math.hypot(x2 - x1, y2 - y1)
console.log(distance([0, 0], [3, 4]))

const inventory = { apples: 4, pears: 0, plums: 12 }
for (const [fruit, count] of Object.entries(inventory)) {
  console.log(`${fruit}: ${count}`)
}

const people = [
  { name: "Ana", city: "Lisbon" },
  { name: "Kofi", city: "Accra" },
]
for (const { name, city } of people) {
  console.log(`${name} lives in ${city}`)
}

function minMax(values) {
  return [Math.min(...values), Math.max(...values)]
}
const [smallest, largest] = minMax([4, 9, -2, 7])
console.log(smallest, largest)

function parseRecord(line) {
  const [name, score] = line.split(":")
  return { name, score: Number(score) }
}
const { name: winner, score } = parseRecord("Zoe:97")
console.log(winner, score)

try {
  throw { code: 404, reason: "Not Found" }
} catch ({ code, reason }) {
  console.log("caught", code, reason)
}

const matrix = [[1, 2], [3, 4]]
for (const [rowIndex, [left, right]] of matrix.entries()) {
  console.log(`row ${rowIndex}: ${left + right}`)
}
