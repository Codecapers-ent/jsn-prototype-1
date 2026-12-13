// Finds pairs and triples that add up to a target, leaving the nested loops with labelled break.
const prices = [12, 7, 30, 18, 25, 3, 41]

function findPair(target) {
  let result = null
  search: for (let first = 0; first < prices.length; first++) {
    for (let second = first + 1; second < prices.length; second++) {
      if (prices[first] + prices[second] === target) {
        result = [prices[first], prices[second]]
        break search
      }
    }
  }
  return result
}
console.log("pair for 37:", findPair(37))
console.log("pair for 100:", findPair(100))

function countTriples(target) {
  let count = 0
  let checked = 0
  first: for (let first = 0; first < prices.length; first++) {
    second: for (let second = first + 1; second < prices.length; second++) {
      if (prices[first] + prices[second] > target) {
        continue first
      }
      for (let third = second + 1; third < prices.length; third++) {
        checked++
        const sum = prices[first] + prices[second] + prices[third]
        if (sum === target) {
          count++
          continue second
        }
      }
    }
  }
  return `${count} triples for ${target} after ${checked} checks`
}
console.log(countTriples(40))
console.log(countTriples(55))

const cleanup = []
outer: for (const group of [["a", "b"], ["c", "stop", "d"], ["e"]]) {
  for (const item of group) {
    try {
      if (item === "stop") {
        break outer
      }
      cleanup.push(item)
    } finally {
      cleanup.push(`after ${item}`)
    }
  }
}
console.log("finally runs as break leaves the loops:", cleanup.join(" "))
