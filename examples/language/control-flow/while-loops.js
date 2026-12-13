// Runs while and do-while loops: a Collatz sequence, digit reversal and a menu that runs once.
function collatz(start) {
  const steps = [start]
  let value = start
  while (value !== 1) {
    value = value % 2 === 0 ? value / 2 : 3 * value + 1
    steps.push(value)
  }
  return steps
}
console.log(collatz(6).join(" -> "))
console.log("steps for 27:", collatz(27).length - 1)

function reverseDigits(number) {
  let reversed = 0
  while (number > 0) {
    reversed = reversed * 10 + (number % 10)
    number = Math.floor(number / 10)
  }
  return reversed
}
console.log(reverseDigits(12345), reverseDigits(1200))

let attempts = 0
do {
  attempts++
  console.log("do-while body runs at least once, attempt", attempts)
} while (attempts < 0)

const queue = ["first", "second", "third"]
let processed = ""
do {
  processed += queue.shift() + ";"
} while (queue.length > 0)
console.log(processed)

let index = 10
while (index --> 7) {
  console.log("countdown", index)
}

let found = -1
const haystack = [4, 8, 15, 16, 23, 42]
let position = 0
while (true) {
  if (haystack[position] === 23) {
    found = position
    break
  }
  position++
}
console.log("found 23 at", found)
