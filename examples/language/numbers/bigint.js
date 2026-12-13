// Computes exact large integers with BigInt literals and operators.
const big = 2n ** 64n
console.log(big, typeof big)
console.log(String(big - 1n))
console.log(12345678901234567890n * 98765432109876543210n)
console.log(7n / 2n, -7n / 2n, 7n % 3n, -7n % 3n)
console.log(1n << 70n, -256n >> 4n, 0b1010n & 0b0110n, 5n | 2n, 5n ^ 1n, ~5n)
console.log(10n === 10n, 10n == 10, 10n === 10, 2n < 3, 3n > 2.5, 0n ? "truthy" : "falsy")
console.log(BigInt(9007199254740993), BigInt("9007199254740993"), BigInt.asUintN(8, 257n), BigInt.asIntN(8, 255n))

function factorial(value) {
  let result = 1n
  for (let factor = 2n; factor <= value; factor++) {
    result *= factor
  }
  return result
}
console.log("30! =", factorial(30n).toString())
console.log("digits in 100!:", factorial(100n).toString().length)

try {
  1n + 1
} catch (error) {
  console.log("mixing BigInt and Number throws", error.name)
}
try {
  1n / 0n
} catch (error) {
  console.log("dividing a BigInt by zero throws", error.name)
}
console.log(Number(2n ** 53n + 1n), parseInt("123n"), `${-0n}`, (255n).toString(16))
