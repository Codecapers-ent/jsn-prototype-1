//
// BigInt arithmetic is exact at any size. Division truncates toward zero, the remainder takes the
// sign of the dividend, and ** needs a non-negative exponent.
//

console.log(2n ** 64n, -(2n ** 63n), 2n ** 200n)
console.log(7n / 2n, -7n / 2n, 7n % 3n, -7n % 3n, 7n % -3n)
console.log(123456789012345678901234567890n * 987654321098765432109876543210n)
console.log(10n ** 30n - 1n, 10n ** 30n / 7n, 10n ** 30n % 7n)
console.log(
  5n & 3n,
  5n | 3n,
  5n ^ 3n,
  ~5n,
  -5n & 0xffn,
  1n << 100n,
  -1n >> 10n,
  (2n ** 100n) >> 98n,
)
console.log(0n === -0n, 1n == 1, 1n === 1, 2n > 1, 1n < 1.5, 10n > 9.99, "10" == 10n, 0n == "")
console.log(
  typeof 1n,
  typeof Object(1n),
  BigInt(9007199254740993),
  BigInt("0x1f"),
  BigInt("  -42  "),
  BigInt(true),
)
console.log(-(-3n), 3n - 5n, 0n * -1n, String(-0n))

try {
  1n / 0n
} catch (error) {
  console.log(error.constructor.name)
}
try {
  2n ** -1n
} catch (error) {
  console.log(error.constructor.name)
}
try {
  BigInt(1.5)
} catch (error) {
  console.log(error.constructor.name)
}
try {
  BigInt("1.5")
} catch (error) {
  console.log(error.constructor.name)
}
try {
  ;+1n
} catch (error) {
  console.log(error.constructor.name)
}
try {
  1n >>> 0n
} catch (error) {
  console.log(error.constructor.name)
}
let counter = 0n
counter++
counter += 10n
console.log(counter, counter--, counter)
