// Unpacks arrays and other iterables: skipping, defaults, rest, nesting and swaps.
const colors = ["red", "green", "blue", "yellow"]
const [first, second] = colors
console.log(first, second)

const [, , third] = colors
console.log("skipped two:", third)

const [head, ...tail] = colors
console.log(head, tail)

const [only, missing = "fallback", alsoMissing] = ["one"]
console.log(only, missing, alsoMissing)

const [[innerFirst, innerSecond], [innerThird]] = [[1, 2], [3]]
console.log(innerFirst, innerSecond, innerThird)

let left = "left"
let right = "right"
;[left, right] = [right, left]
console.log("swapped:", left, right)

const numbers = [5, 3, 8, 1]
;[numbers[0], numbers[3]] = [numbers[3], numbers[0]]
console.log("swapped elements:", numbers.join(","))

const [firstLetter, ...otherLetters] = "jsn"
console.log(firstLetter, otherLetters)

const [setFirst, setSecond] = new Set(["a", "b", "c"])
console.log("from a set:", setFirst, setSecond)

const [[mapKey, mapValue]] = new Map([["key", "value"]])
console.log("from a map:", mapKey, mapValue)

function* naturals() {
  let value = 1
  while (true) {
    yield value++
  }
}
const [one, two, three] = naturals()
console.log("from an endless generator:", one, two, three)

let counter = 0
const [lazy = ++counter, eager = ++counter] = [10]
console.log("defaults run only when needed:", lazy, eager, counter)
