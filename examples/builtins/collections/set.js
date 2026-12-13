//
// Set keeps unique values of any type in insertion order, comparing them with SameValueZero.
//

const set = new Set([3, 1, 3, NaN, NaN, -0, 0, "3"])
console.log(set.size, [...set].map(String).join(","))
console.log(set.has(NaN), set.has(0), set.has("1"), set.add(4) === set)
console.log(set.delete(3), set.delete(3), set.size)

const unique = [...new Set("mississippi")].join("")
console.log(unique)

const letters = new Set(["a", "b", "c"])
const visited = []
for (const letter of letters) {
  visited.push(letter)
  if (letter === "a") {
    letters.delete("b")
    letters.add("d")
  }
}
console.log(visited.join(","))

console.log([...letters.entries()].map((pair) => pair.join("=")).join(","))
console.log(
  Set.prototype.keys === Set.prototype.values,
  Set.prototype[Symbol.iterator] === Set.prototype.values,
)
letters.forEach((value, sameValue, whole) => {
  console.log(value === sameValue, whole === letters)
})
letters.clear()
console.log(letters.size)

const objects = new Set()
objects.add({}).add({})
console.log(objects.size)
