//
// The Math functions whose results are exact for every input: rounding, sign, absolute value,
// minimum and maximum, square and cube roots of perfect powers, hypot of whole triangles, clz32,
// imul and fround.
//

console.log(
  Math.round(2.5),
  Math.round(-2.5),
  Math.round(2.4),
  Math.round(-0.4),
  Math.round(0.49999999999999994),
)
console.log(Math.floor(-1.5), Math.ceil(-1.5), Math.trunc(-1.5), Math.trunc(1.9), Math.ceil(-0.5))
console.log(Math.sign(-3), Math.sign(0), Math.sign(-0), Math.sign(7), Math.sign("x"))
console.log(Math.abs(-5.5), Math.abs(-0), Math.abs(null), Math.abs("-2"))
console.log(
  Math.max(),
  Math.min(),
  Math.max(1, 5, 3),
  Math.min(1, -5, 3),
  Math.max(1, NaN),
  Math.max(-0, 0),
  Math.min(0, -0),
)
console.log(Math.sqrt(144), Math.sqrt(-1), Math.sqrt(-0), Math.cbrt(-27), Math.cbrt(1000))
console.log(
  Math.hypot(3, 4),
  Math.hypot(5, 12),
  Math.hypot(),
  Math.hypot(-3),
  Math.hypot(1, Infinity, NaN),
)
console.log(Math.pow(2, 10), Math.pow(4, 0.5), Math.pow(-8, 1 / 3), Math.pow(10, -2))
console.log(Math.clz32(1), Math.clz32(0), Math.clz32(0x80000000), Math.clz32(-1), Math.clz32(3.9))
console.log(Math.imul(3, 4), Math.imul(0xffffffff, 5), Math.imul(0x7fffffff, 2), Math.imul(-2, -3))
console.log(Math.fround(5.5), Math.fround(5.05), Math.fround(2 ** 128), Math.fround(1e-50))
console.log(Math.exp(0), Math.log(1), Math.log(0), Math.log(-1), Math.log2(1024), Math.log10(1000))
console.log(
  Math.sin(0),
  Math.cos(0),
  Math.tan(0),
  Math.atan2(0, -0),
  Math.atan2(-0, 0),
  Math.asin(2),
)
console.log(
  Math.expm1(0),
  Math.log1p(0),
  Math.sinh(0),
  Math.cosh(0),
  Math.tanh(Infinity),
  Math.atanh(1),
)
console.log(
  Math.asinh(-0),
  Math.acosh(1),
  Math.acosh(0.5),
  Math.acos(1),
  Math.atan(Infinity) * 2 === Math.PI,
)
