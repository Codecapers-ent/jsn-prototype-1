//
// The Number constants and the checks Number.isInteger, isSafeInteger, isFinite and isNaN, which,
// unlike the global isFinite and isNaN, never convert their argument.
//

console.log(Number.EPSILON === 2 ** -52, Number.MAX_SAFE_INTEGER, Number.MIN_SAFE_INTEGER)
console.log(
  Number.MAX_VALUE,
  Number.MIN_VALUE,
  Number.POSITIVE_INFINITY,
  Number.NEGATIVE_INFINITY,
  Number.NaN,
)
console.log(Number.MAX_SAFE_INTEGER + 1 === Number.MAX_SAFE_INTEGER + 2)
console.log(Math.abs(0.3 - (0.1 + 0.2)) < Number.EPSILON)

console.log(
  Number.isInteger(5),
  Number.isInteger(5.0),
  Number.isInteger(5.5),
  Number.isInteger("5"),
  Number.isInteger(Infinity),
)
console.log(
  Number.isSafeInteger(2 ** 53 - 1),
  Number.isSafeInteger(2 ** 53),
  Number.isSafeInteger(3.1),
)
console.log(
  Number.isFinite(1),
  Number.isFinite("1"),
  isFinite("1"),
  Number.isFinite(Infinity),
  isFinite(null),
)
console.log(Number.isNaN(NaN), Number.isNaN("abc"), isNaN("abc"), isNaN(undefined), isNaN(null))

console.log(0.1 * 3, 9007199254740993, 0.1 + 0.7, 1.1 * 1.1)
console.log(1 / 0, -1 / 0, 0 / 0, Object.is(1 / -Infinity, -0), -0 === 0)
console.log(5 % 3, -5 % 3, 5 % -3, 5.5 % 2, Object.is(-4 % 2, -0), 1 % 0)
console.log(2 ** 10, (-2) ** 3, 2 ** -1, 0 ** 0, NaN ** 0, 1 ** Infinity)
console.log((7 / 2) | 0, (-7 / 2) | 0, 1 << 31, 1 << 32, -1 >>> 0, -1 >>> 28, (2 ** 32 + 5) | 0)
console.log(0xff & 0x0f, 0xf0 | 0x0f, 0xff ^ 0x0f, ~5, 5 >> 1, -5 >> 1)
