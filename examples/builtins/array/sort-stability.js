//
// Array.prototype.sort sorts in place, by string order without a comparator and by the
// comparator's sign with one. The sort is stable: elements that compare equal keep their order.
// undefined values go to the end and holes after them.
//

console.log([10, 9, 1, 100, 25].sort().join(","))
console.log([10, 9, 1, 100, 25].sort((a, b) => a - b).join(","))
console.log([10, 9, 1, 100, 25].sort((a, b) => b - a).join(","))
console.log(["banana", "Apple", "cherry", "apple"].sort().join(","))
console.log(["é", "e", "z", "a"].sort().join(","))

const people = [
  { name: "Ann", age: 30 },
  { name: "Bob", age: 25 },
  { name: "Cid", age: 30 },
  { name: "Dee", age: 25 },
  { name: "Eve", age: 35 },
  { name: "Fay", age: 25 },
]
console.log(
  people
    .sort((a, b) => a.age - b.age)
    .map((person) => person.name)
    .join(","),
)

const many = []
for (let index = 0; index < 200; index++) {
  many.push({ key: index % 3, order: index })
}
many.sort((a, b) => a.key - b.key)
let stable = true
for (let index = 1; index < many.length; index++) {
  if (many[index - 1].key === many[index].key && many[index - 1].order > many[index].order) {
    stable = false
  }
}
console.log("stable over 200 items: " + stable)
console.log(many[0].order, many[66].order, many[67].order, many[199].order)

const sparse = [3, undefined, , 1, undefined, , 2]
sparse.sort()
console.log(sparse.length, JSON.stringify(sparse), 5 in sparse, 6 in sparse)

const original = [3, 1, 2]
const returned = original.sort()
console.log(returned === original)

console.log([true, false, null, 2, "1"].sort().map(String).join(","))
try {
  ;[2, 1].sort("comparator")
} catch (error) {
  console.log(error.constructor.name)
}
