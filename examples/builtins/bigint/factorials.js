//
// Large factorials and Fibonacci numbers, whose exact values need hundreds of digits.
//

function factorial(n) {
  let result = 1n
  for (let index = 2n; index <= n; index++) {
    result *= index
  }
  return result
}
console.log(factorial(25n))
console.log(factorial(100n))
const big = factorial(500n).toString()
console.log(big.length, big.slice(0, 20), big.slice(-130, -124))

function fibonacci(n) {
  let a = 0n
  let b = 1n
  for (let index = 0; index < n; index++) {
    ;[a, b] = [b, a + b]
  }
  return a
}
console.log(fibonacci(300))

function modularPower(base, exponent, modulus) {
  let result = 1n
  base %= modulus
  while (exponent > 0n) {
    if (exponent & 1n) {
      result = (result * base) % modulus
    }
    exponent >>= 1n
    base = (base * base) % modulus
  }
  return result
}
console.log(modularPower(2n, 10n ** 18n, 1000000007n))
console.log(modularPower(3n, 2n ** 127n - 2n, 2n ** 127n - 1n))
