// Computes factorials, Fibonacci numbers and powers with plain recursion.
function factorial(value) {
  return value <= 1 ? 1 : value * factorial(value - 1)
}
for (const value of [0, 1, 5, 10, 20, 25]) {
  console.log(`${value}! = ${factorial(value)}`)
}

function fibonacci(position) {
  if (position < 2) {
    return position
  }
  return fibonacci(position - 1) + fibonacci(position - 2)
}
const sequence = []
for (let position = 0; position < 15; position++) {
  sequence.push(fibonacci(position))
}
console.log(sequence.join(" "))

function power(base, exponent) {
  if (exponent === 0) {
    return 1
  }
  const half = power(base, Math.floor(exponent / 2))
  return exponent % 2 === 0 ? half * half : half * half * base
}
console.log(power(2, 30), power(3, 13), power(1.5, 3))

function greatestCommonDivisor(first, second) {
  return second === 0 ? first : greatestCommonDivisor(second, first % second)
}
console.log(greatestCommonDivisor(1071, 462), greatestCommonDivisor(17, 5))

function sumDigits(value) {
  return value < 10 ? value : (value % 10) + sumDigits(Math.floor(value / 10))
}
console.log(sumDigits(987654321))

function deepCount(depth) {
  return depth === 0 ? 0 : 1 + deepCount(depth - 1)
}
console.log("1000 nested calls:", deepCount(1000))
