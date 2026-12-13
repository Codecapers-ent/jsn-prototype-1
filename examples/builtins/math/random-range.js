//
// Math.random returns a number in [0, 1). The program checks that range over many calls and prints
// only the result of the check, since the values differ on every run.
//

let inRange = true
let distinct = new Set()
for (let index = 0; index < 1000; index++) {
  const value = Math.random()
  if (!(value >= 0 && value < 1)) {
    inRange = false
  }
  distinct.add(value)
}
console.log("in range: " + inRange)
console.log("mostly distinct: " + (distinct.size > 990))

const dice = new Set()
for (let index = 0; index < 1000; index++) {
  dice.add(Math.floor(Math.random() * 6) + 1)
}
console.log("dice faces: " + [...dice].sort().join(","))
