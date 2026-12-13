//
// Object.fromEntries builds an object from any iterable of key and value pairs, and Object.groupBy
// and Map.groupBy sort items into groups by a key the callback returns, in the order the items
// came.
//

const prices = Object.fromEntries([
  ["apple", 1.5],
  ["pear", 2],
])
console.log(prices.apple, prices.pear)

const fromMap = Object.fromEntries(
  new Map([
    ["one", 1],
    ["two", 2],
  ]),
)
console.log(JSON.stringify(fromMap))

const doubled = Object.fromEntries(
  Object.entries({ a: 1, b: 2 }).map(([key, value]) => [key, value * 2]),
)
console.log(JSON.stringify(doubled))

const numbers = [1, 2, 3, 4, 5, 6, 7]
const byParity = Object.groupBy(numbers, (number) => (number % 2 === 0 ? "even" : "odd"))
console.log(Object.getPrototypeOf(byParity))
console.log(Object.keys(byParity).join(","))
console.log(byParity.odd.join(","), byParity.even.join(","))

const words = ["kiwi", "fig", "plum", "date", "apple"]
const byLength = Map.groupBy(words, (word, index) => word.length + (index > 3 ? 10 : 0))
for (const [length, group] of byLength) {
  console.log(length, group.join(","))
}

const grouped = Object.groupBy("aabcb", (letter) => letter)
console.log(JSON.stringify(grouped))
