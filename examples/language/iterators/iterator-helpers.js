// Chains the ES2025 iterator helpers lazily over a generator and over Iterator.from.
function* naturals() {
  let value = 1
  while (true) {
    console.log("  producing", value)
    yield value++
  }
}

const firstSquaresOfOdds = naturals()
  .filter(value => value % 2 === 1)
  .map(value => value * value)
  .take(3)
console.log("nothing produced yet")
console.log(firstSquaresOfOdds.toArray())

console.log(naturals().drop(2).take(2).toArray())
console.log(Iterator.from([1, 2, 3, 4]).reduce((sum, value) => sum + value, 0))
console.log(Iterator.from(["a", "b"]).flatMap(letter => [letter, letter.toUpperCase()]).toArray())
console.log([10, 20, 30].values().some(value => value > 25), [10, 20].values().every(value => value > 15))
console.log([5, 8, 13].values().find(value => value > 6))
const seen = []
;["x", "y"].values().forEach((value, index) => seen.push(`${index}:${value}`))
console.log(seen.join(" "))
