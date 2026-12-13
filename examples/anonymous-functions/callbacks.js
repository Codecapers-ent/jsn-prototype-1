//
// Passes anonymous function expressions and arrow functions as callbacks: to the array methods,
// to sort as a comparator, to replace on a string, to a function of our own that calls them, and
// to setTimeout.
//

const scores = [
  { name: "ada", points: 31 },
  { name: "bo", points: 12 },
  { name: "cy", points: 47 },
  { name: "di", points: 12 },
]

const names = scores.map(function (score) {
  return score.name
})
console.log("map with a function expression:", names.join(" "))

const high = scores.filter((score) => score.points > 20).map((score) => score.name)
console.log("filter with an arrow:", high.join(" "))

const total = scores.reduce(function (sum, score) {
  return sum + score.points
}, 0)
console.log("reduce:", total)

const sorted = scores.slice().sort(function (left, right) {
  if (left.points !== right.points) {
    return right.points - left.points
  }
  return left.name < right.name ? -1 : 1
})
const sortedText = sorted.map((score) => `${score.name}=${score.points}`).join(" ")
console.log("sort with a comparator:", sortedText)

console.log("find:", scores.find((score) => score.points === 12).name)
console.log("findLast:", scores.findLast((score) => score.points === 12).name)
const someHigh = scores.some((score) => score.points > 40)
const everyHigh = scores.every((score) => score.points > 40)
console.log("some and every:", someHigh, everyHigh)

const lines = []
scores.forEach(function (score, index, array) {
  lines.push(`${index + 1}/${array.length} ${score.name}`)
})
console.log("forEach with three parameters:", lines.join(", "))

console.log("replace with a callback:", "a-b-c".replace(/[a-c]/g, (letter) => letter.toUpperCase()))

//
// Calls the callback once for each number from one to the count and collects what it returns.
//
function times(count, callback) {
  const results = []
  for (let index = 1; index <= count; index += 1) {
    results.push(callback(index))
  }
  return results
}
console.log("our own function with a callback:", times(4, function (index) {
  return index * index
}).join(" "))

const grouped = Object.groupBy(scores, (score) => (score.points > 20 ? "high" : "low"))
console.log("groupBy:", Object.keys(grouped).join(" "), grouped.low.length)

console.log("flatMap:", [1, 2, 3].flatMap((value) => [value, -value]).join(" "))

setTimeout(function () {
  console.log("setTimeout with a function expression runs last")
}, 0)
console.log("the timer is set")
