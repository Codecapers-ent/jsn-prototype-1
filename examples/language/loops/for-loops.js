// Uses counting for loops: a multiplication table, nested loops and loops with empty parts.
for (let row = 1; row <= 4; row++) {
  let line = ""
  for (let column = 1; column <= 4; column++) {
    line += String(row * column).padStart(4)
  }
  console.log(line)
}

let total = 0
for (let value = 10; value > 0; value -= 3) {
  total += value
}
console.log("sum of 10, 7, 4, 1:", total)

let count = 0
for (;;) {
  if (++count === 5) {
    break
  }
}
console.log("infinite loop broken at", count)

for (let index = 0, squared = 0; index < 4; index++, squared = index * index) {
  console.log(index, squared)
}

const primes = []
for (let candidate = 2; primes.length < 10; candidate++) {
  let isPrime = true
  for (let divisor = 2; divisor * divisor <= candidate; divisor++) {
    if (candidate % divisor === 0) {
      isPrime = false
      break
    }
  }
  if (isPrime) {
    primes.push(candidate)
  }
}
console.log("first primes:", primes.join(" "))

const odds = []
for (let value = 0; value < 10; value++) {
  if (value % 2 === 0) {
    continue
  }
  odds.push(value)
}
console.log("odd numbers:", odds.join(" "))
