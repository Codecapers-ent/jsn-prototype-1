//
// BigInt conversions: toString with a radix, BigInt.asIntN and asUintN wrap to a bit width, and
// mixing BigInt with Number in arithmetic throws a TypeError.
//

const value = 255n
console.log(
  value.toString(),
  value.toString(2),
  value.toString(16),
  (-value).toString(36),
  (2n ** 70n).toString(32),
)
console.log(
  BigInt.asIntN(8, 255n),
  BigInt.asIntN(8, 127n),
  BigInt.asIntN(8, 128n),
  BigInt.asIntN(64, 2n ** 63n),
)
console.log(
  BigInt.asUintN(8, 257n),
  BigInt.asUintN(8, -1n),
  BigInt.asUintN(64, -1n),
  BigInt.asUintN(0, 5n),
)
console.log(BigInt.asIntN(1, 1n), BigInt.asIntN(200, -(2n ** 199n)))
console.log(Number(2n ** 64n), Number(2n ** 53n + 1n), parseInt("123n"), Number(-5n))
console.log(BigInt(Number.MAX_SAFE_INTEGER) + 2n, BigInt("0b1010"), BigInt("0o777"), BigInt(""))
console.log(1n + "", `${2n ** 10n}`, [1n, 2n].join(","), JSON.stringify({ big: String(3n) }))

function attempt(label, action) {
  try {
    console.log(label, action())
  } catch (error) {
    console.log(label, error.constructor.name)
  }
}
attempt("1n + 1:", () => 1n + 1)
attempt("Math.max(1n):", () => Math.max(1n))
attempt("JSON:", () => JSON.stringify({ big: 1n }))
attempt("BigInt(NaN):", () => BigInt(NaN))
attempt("new BigInt:", () => new BigInt(1))
attempt("BigInt('x'):", () => BigInt("x"))
attempt("1n < 'x':", () => 1n < "x")
attempt("sort:", () => [3n, 1n, 2n].sort((a, b) => (a < b ? -1 : a > b ? 1 : 0)).join(","))
console.log(BigInt.prototype.valueOf.call(Object(7n)), typeof BigInt.prototype.toLocaleString)
