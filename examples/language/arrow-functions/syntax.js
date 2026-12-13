// Writes arrow functions in each of their forms.
const square = value => value * value
const add = (left, right) => left + right
const answer = () => 42
const makePoint = (x, y) => ({ x, y })
const longer = (values) => {
  const total = values.reduce((sum, value) => sum + value, 0)
  return total / values.length
}
const withDefaults = (name = "guest", ...tags) => `${name} [${tags.join(",")}]`
const destructured = ({ title, year = 2000 }, [first]) => `${title} (${year}) ${first}`

console.log(square(7), add(2, 3), answer())
console.log(makePoint(1, 2))
console.log(longer([2, 4, 9]))
console.log(withDefaults(), withDefaults("ann", "admin", "editor"))
console.log(destructured({ title: "Film" }, ["first"]))
console.log([1, 2, 3].map(value => value * 10))
console.log((value => value + 1)(1))
const curried = first => second => third => first + second + third
console.log(curried(1)(2)(3))
console.log("arrows have no prototype:", square.prototype)
try {
  new square(1)
} catch (error) {
  console.log("calling an arrow with new throws", error.name)
}
